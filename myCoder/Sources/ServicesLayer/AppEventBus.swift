import Combine
import Foundation

import MyCoderCore
import MyCoderStorage
/// Событийная шина приложения (директива владельца 2026-12-05).
///
/// Все значимые события — запросы инструментов и разрешений, вопросы
/// пользователю, старт/стоп генерации и цели, API-действия — публикуются
/// сюда и отдаются через `GET /api/events` (long-poll: `since` + `wait`).
/// Клиент читает поток, видит pending-запросы в каждом ответе и отвечает
/// действиями `toolApproval.resolve` / `question.answer` / `goal.*`.
/// Потокобезопасна: публикация возможна с любого потока, читатели ждут на
/// продолжениях без блокировки потоков.
/// `@unchecked Sendable`: разделяемое состояние либо под `lock`
/// (`buffer`/`nextSeq`/`waiters`, у каждого waiter свой лок), либо
/// трогается только на главном акторе (`cancellables`/`goalObserver` в
/// `install`, трекеры — через sink на main). Это и требуется
/// NotificationCenter-наблюдателю с любого потока.
package final class AppEventBus: @unchecked Sendable {

    package static let shared = AppEventBus()

    /// Максимум событий в кольцевом буфере.
    package static let bufferCapacity = 1000

    /// Одно событие шины.
    package struct Event {
        package let seq: Int64
        package let time: TimeInterval
        package let type: String
        package let payload: [String: Any]

        /// - Input: нет.
        /// - Output: словарь `{seq, time, type, payload}` для JSON-ответа.
        /// - What: payload вкладывается как есть (значения JSON-совместимы).
        /// - Dependencies: нет.
        package var dictionary: [String: Any] {
            ["seq": seq, "time": time, "type": type, "payload": payload]
        }
    }

    private final class WaiterBox {
        package let seq: Int64
        package var continuation: CheckedContinuation<[Event], Never>?
        package var resumed = false
        package let lock = NSLock()

        /// - Input: `seq` — после какого номера ждёт клиент.
        /// - Output: нет — хранит seq ожидания.
        /// - What: бокс одного ожидающего long-poll запроса.
        /// - Dependencies: нет.
        package init(seq: Int64) { self.seq = seq }
    }

    package final class QuestionTracker {
        package var last: PendingQuestionRequest?
    }

    package final class LoadingTracker {
        package var last = false
    }

    package let lock = NSLock()
    private var buffer: [Event] = []
    private var nextSeq: Int64 = 1
    private var waiters: [WaiterBox] = []
    package var cancellables: [AnyCancellable] = []
    package var goalObserver: NSObjectProtocol?
    package let questionTracker = QuestionTracker()
    package let loadingTracker = LoadingTracker()

    /// - Input: нет.
    /// - Output: нет — пустая шина.
    /// - What: внутренний init — у тестов свой экземпляр, прод использует `shared`.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: нет.
    /// - Output: seq последнего опубликованного события (0 — событий ещё нет).
    /// - What: точка входа для long-poll клиента (`since` следующего запроса).
    /// - Dependencies: нет.
    package var lastSeq: Int64 {
        lock.lock(); defer { lock.unlock() }
        return nextSeq - 1
    }

    /// - Input: `type` — имя события; `payload` — JSON-совместимые данные.
    /// - Output: нет — событие добавлено в буфер, ожидающие разбужены.
    /// - What: seq назначается монотонно под локом; буфер обрезан до
    ///   `bufferCapacity` с головы.
    /// - Dependencies: нет.
    package func publish(_ type: String, payload: [String: Any]) {
        let event: Event
        let toWake: [WaiterBox]
        lock.lock()
        event = Event(seq: nextSeq, time: Date().timeIntervalSince1970, type: type, payload: payload)
        nextSeq += 1
        buffer.append(event)
        if buffer.count > Self.bufferCapacity {
            buffer.removeFirst(buffer.count - Self.bufferCapacity)
        }
        toWake = waiters
        lock.unlock()
        for waiter in toWake { finish(waiter) }
    }

    /// - Input: `seq` — клиентodown номер, после которого нужны события.
    /// - Output: события с большим seq в порядке публикации.
    /// - What: синхронный срез буфера (без ожидания).
    /// - Dependencies: нет.
    package func buffered(after seq: Int64) -> [Event] {
        lock.lock(); defer { lock.unlock() }
        return bufferedLocked(after: seq)
    }

    /// - Input: `seq` — после какого номера читать; `waitTimeout` — сколько ждать.
    /// - Output: события после `seq` (возможно пустой список по таймауту).
    /// - What: если события уже есть — сразу; иначе suspend до следующей
    ///   публикации или таймаута. Блокировки потоков нет: ожидание на продолжении.
    /// - Dependencies: нет.
    package func events(after seq: Int64, waitTimeout: TimeInterval) async -> [Event] {
        let ready = buffered(after: seq)
        guard ready.isEmpty, waitTimeout > 0 else { return ready }
        let box = WaiterBox(seq: seq)
        return await withCheckedContinuation { (continuation: CheckedContinuation<[Event], Never>) in
            box.lock.lock(); box.continuation = continuation; box.lock.unlock()
            lock.lock(); waiters.append(box); lock.unlock()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, waitTimeout) * 1_000_000_000))
                self?.finish(box)
            }
        }
    }


    /// - Input: `request` — новое значение pending-вопроса.
    /// - Output: нет — публикует pending/resolved при переходе.
    /// - What: diff против последнего виденного значения трекера.
    /// - Dependencies: `AppEventPayloads.questionPayload`.
    package func questionChanged(_ request: PendingQuestionRequest?) {
        let previous = questionTracker.last
        guard previous != request else { return }
        questionTracker.last = request
        if let request {
            publish("question.pending", payload: AppEventPayloads.questionPayload(request))
        } else if let previous {
            publish("question.resolved", payload: ["requestId": previous.requestID, "sessionId": previous.sessionID])
        }
    }

    /// - Input: `loading` — новое значение флага генерации.
    /// - Output: нет — публикует started/stopped при переходе.
    /// - What: diff против последнего виденного значения трекера.
    /// - Dependencies: нет.
    package func loadingChanged(_ loading: Bool) {
        guard loadingTracker.last != loading else { return }
        loadingTracker.last = loading
        publish(loading ? "generation.started" : "generation.stopped", payload: ["isLoading": loading])
    }

    /// - Input: нет.
    /// - Output: нет — публикует `goal.changed` с актуальной активной целью.
    /// - What: перечитывает стор целей; payload — сводка активной цели или null.
    /// - Dependencies: `GoalStore`, `AppEventPayloads.goalSummary`, `publish`.
    package func publishGoalChanged() {
        let goals = GoalStore.load(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        let active = goals.first { $0.state == .active }
        let payload: [String: Any] = ["activeGoal": active.map(AppEventPayloads.goalSummary) ?? NSNull()]
        publish("goal.changed", payload: payload)
    }

    /// - Input: `seq`.
    /// - Output: срез буфера после seq (вызывается под локом).
    /// - What: фильтр по seq без копирования лишнего при пустом результате.
    /// - Dependencies: нет.
    private func bufferedLocked(after seq: Int64) -> [Event] {
        buffer.filter { $0.seq > seq }
    }

    /// - Input: `box` — ожидающий запрос.
    /// - Output: нет — продолжение возобновлено ровно один раз.
    /// - What: снимает waiter из списка и отдаёт ему актуальный срез буфера.
    /// - Dependencies: нет.
    private func finish(_ box: WaiterBox) {
        lock.lock()
        waiters.removeAll { $0 === box }
        let slice = bufferedLocked(after: box.seq)
        lock.unlock()
        box.lock.lock()
        guard !box.resumed, let continuation = box.continuation else {
            box.lock.unlock()
            return
        }
        box.resumed = true
        box.continuation = nil
        box.lock.unlock()
        continuation.resume(returning: slice)
    }
}

/// Строители payload событий: один вид данных для шины, эндпоинта
/// `/api/events` и действий-ответов.
package enum AppEventPayloads {

    /// - Input: запрос разрешения, сессия и сообщение ассистента.
    /// - Output: словарь payload события `tool.approval.pending`.
    /// - What: всё нужное клиенту для решения: id, инструмент, текст, сессия.
    /// - Dependencies: `PendingToolApproval`.
    package static func approvalPayload(_ approval: PendingToolApproval, sessionID: String, assistantID: String) -> [String: Any] {
        [
            "id": approval.id,
            "callId": approval.callID,
            "tool": approval.tool,
            "message": approval.message,
            "sessionId": sessionID,
            "assistantId": assistantID,
            "isDestructive": approval.isDestructive,
            "accessGrant": approval.accessGrant ?? NSNull(),
            "createdAt": approval.createdAt.timeIntervalSince1970
        ]
    }

    /// - Input: `request` — ожидающий вопрос пользователю.
    /// - Output: словарь payload события `question.pending`.
    /// - What: вопросы с опциями как есть; клиент отвечает `question.answer`.
    /// - Dependencies: `PendingQuestionRequest`.
    package static func questionPayload(_ request: PendingQuestionRequest) -> [String: Any] {
        [
            "requestId": request.requestID,
            "sessionId": request.sessionID,
            "questions": request.questions.map { question in
                [
                    "id": question.id,
                    "header": question.header,
                    "prompt": question.prompt,
                    "allowsMultiple": question.allowsMultiple,
                    "options": question.options.map { option in
                        ["id": option.id, "label": option.label, "description": option.description] as [String: Any]
                    }
                ] as [String: Any]
            }
        ]
    }

    /// - Input: `goal` — цель из стора.
    /// - Output: сводка `{id, title, state, planDone, planTotal}`.
    /// - What: компактный вид цели для событий и pending-снапшота.
    /// - Dependencies: `UserGoal`.
    package static func goalSummary(_ goal: UserGoal) -> [String: Any] {
        [
            "id": goal.id.uuidString,
            "title": goal.title,
            "state": goal.state.rawValue,
            "planDone": goal.plan.filter { $0.status == .done }.count,
            "planTotal": goal.plan.count
        ]
    }
}
