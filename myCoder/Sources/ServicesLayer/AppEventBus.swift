import Combine
import Foundation
import Synchronization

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
/// Книга, п. 4.2: всё изменяемое состояние — буфер, счётчик, ожидающие,
/// трекеры переходов и подписки — лежит под `Mutex`, поэтому класс
/// `Sendable` без `@unchecked` (раньше — `NSLock` и обещание в комментарии).
package final class AppEventBus: Sendable {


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

    /// Один ожидающий long-poll запрос. Продолжение под своим `Mutex`:
    /// забрать его можно ровно один раз (событие и таймаут не возобновят дважды).
    private final class WaiterBox: Sendable {
        let seq: Int64
        private let slot = Mutex<CheckedContinuation<[Event], Never>?>(nil)

        /// - Input: `seq` — после какого номера ждёт клиент.
        /// - Output: нет — хранит seq ожидания.
        /// - What: бокс одного ожидающего long-poll запроса.
        /// - Dependencies: нет.
        init(seq: Int64) { self.seq = seq }

        /// - Input: продолжение ожидающего запроса.
        /// - Output: нет.
        /// - What: кладёт продолжение в бокс до регистрации в шине.
        /// - Dependencies: `Mutex`.
        func arm(_ continuation: CheckedContinuation<[Event], Never>) {
            slot.withLock { $0 = continuation }
        }

        /// - Input: нет.
        /// - Output: продолжение при первом вызове, затем nil.
        /// - What: чтение и обнуление — одна секция.
        /// - Dependencies: `Mutex`.
        func take() -> CheckedContinuation<[Event], Never>? {
            slot.withLock { slot in
                let taken = slot
                slot = nil
                return taken
            }
        }
    }

    /// Буфер событий и ожидающие; живут только внутри `Mutex`.
    private struct Core {
        var buffer: [Event] = []
        var nextSeq: Int64 = 1
        var waiters: [WaiterBox] = []
    }

    /// Последние увиденные значения для diff-публикаций и подписки `install`.
    private struct Watch {
        var question: PendingQuestionRequest?
        var loading = false
        var subscriptions: [AnyCancellable] = []
        var goalObserver: NSObjectProtocol?
    }

    private let core = Mutex(Core())
    private let watch = Mutex(Watch())

    /// - Input: нет.
    /// - Output: нет — пустая шина.
    /// - What: внутренний init — у тестов свой экземпляр, прод использует `shared`.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: нет.
    /// - Output: seq последнего опубликованного события (0 — событий ещё нет).
    /// - What: точка входа для long-poll клиента (`since` следующего запроса).
    /// - Dependencies: `Mutex`.
    package var lastSeq: Int64 {
        core.withLock { $0.nextSeq - 1 }
    }

    /// - Input: `type` — имя события; `payload` — JSON-совместимые данные.
    /// - Output: нет — событие добавлено в буфер, ожидающие разбужены.
    /// - What: seq назначается монотонно в одной секции с записью в буфер;
    ///   буфер обрезан до `bufferCapacity` с головы; ожидающие будятся вне секции.
    /// - Dependencies: `Mutex`.
    package func publish(_ type: String, payload: [String: Any]) {
        let toWake: [WaiterBox] = core.withLock { core in
            core.buffer.append(Event(seq: core.nextSeq, time: Date().timeIntervalSince1970,
                                     type: type, payload: payload))
            core.nextSeq += 1
            if core.buffer.count > Self.bufferCapacity {
                core.buffer.removeFirst(core.buffer.count - Self.bufferCapacity)
            }
            return core.waiters
        }
        for waiter in toWake { finish(waiter) }
    }

    /// - Input: `seq` — клиентский номер, после которого нужны события.
    /// - Output: события с большим seq в порядке публикации.
    /// - What: синхронный срез буфера (без ожидания).
    /// - Dependencies: `Mutex`.
    package func buffered(after seq: Int64) -> [Event] {
        core.withLock { $0.buffer.filter { $0.seq > seq } }
    }

    /// - Input: `seq` — после какого номера читать; `waitTimeout` — сколько ждать.
    /// - Output: события после `seq` (возможно пустой список по таймауту).
    /// - What: если события уже есть — сразу; иначе suspend до следующей
    ///   публикации или таймаута. Проверка буфера и постановка в очередь
    ///   ожидающих — одна секция: событие, пришедшее между ними, не теряется.
    /// - Dependencies: `Mutex`, `WaiterBox`.
    package func events(after seq: Int64, waitTimeout: TimeInterval) async -> [Event] {
        await events(after: seq, waitTimeout: waitTimeout, afterInitialMiss: {}) { finish in
            Task {
                // A cancelled sleeper also completes the waiter, as before.
                defer { finish() }
                do { try await Task.sleep(nanoseconds: UInt64(max(0, waitTimeout) * 1_000_000_000)) }
                catch { return }
            }
        }
    }

    /// - Input: cursor, wait duration, initial miss hook, and timeout scheduler.
    /// - Output: the same long-poll response as the public entry point.
    /// - What: makes the exact race window and timeout decision observable without a wall clock.
    /// - Dependencies: Mutex, WaiterBox.
    func events(after seq: Int64, waitTimeout: TimeInterval, afterInitialMiss: () -> Void,
                scheduleTimeout: (@escaping @Sendable () -> Void) -> Void) async -> [Event] {
        let ready = buffered(after: seq)
        guard ready.isEmpty, waitTimeout > 0 else { return ready }
        afterInitialMiss()
        let box = WaiterBox(seq: seq)
        return await withCheckedContinuation { (continuation: CheckedContinuation<[Event], Never>) in
            box.arm(continuation)
            let arrived = core.withLock { core -> Bool in
                if core.buffer.contains(where: { $0.seq > seq }) { return true }
                core.waiters.append(box)
                return false
            }
            if arrived {
                finish(box)
                return
            }
            scheduleTimeout { [weak self] in self?.finish(box) }
        }
    }

    /// - Input: подписки и наблюдатель уведомлений, собранные `install`.
    /// - Output: true — приняты; false — шина уже подписана (вызывающий их отменяет).
    /// - What: проверка «ещё не подписана» и запись — одна секция.
    /// - Dependencies: `Mutex`.
    package func adoptSubscriptions(_ subscriptions: [AnyCancellable],
                                    goalObserver: NSObjectProtocol) -> Bool {
        watch.withLock { watch in
            guard watch.subscriptions.isEmpty else { return false }
            watch.subscriptions = subscriptions
            watch.goalObserver = goalObserver
            return true
        }
    }

    /// - Input: нет.
    /// - Output: true, если `install` уже подписал шину.
    /// - What: быстрый выход для повторного `install`.
    /// - Dependencies: `Mutex`.
    package var isInstalled: Bool {
        watch.withLock { !$0.subscriptions.isEmpty }
    }

    /// - Input: начальные значения вопроса и флага генерации.
    /// - Output: нет.
    /// - What: задаёт точку отсчёта diff-публикаций (без события).
    /// - Dependencies: `Mutex`.
    package func seedWatch(question: PendingQuestionRequest?, loading: Bool) {
        watch.withLock { watch in
            watch.question = question
            watch.loading = loading
        }
    }

    /// - Input: `request` — новое значение pending-вопроса.
    /// - Output: нет — публикует pending/resolved при переходе.
    /// - What: diff против последнего виденного значения; сравнение и запись —
    ///   одна секция, публикация — вне её.
    /// - Dependencies: `AppEventPayloads.questionPayload`, `Mutex`.
    package func questionChanged(_ request: PendingQuestionRequest?) {
        let previous: PendingQuestionRequest?? = watch.withLock { watch in
            guard watch.question != request else { return .none }
            let old = watch.question
            watch.question = request
            return .some(old)
        }
        guard case .some(let old) = previous else { return }
        if let request {
            publish("question.pending", payload: AppEventPayloads.questionPayload(request))
        } else if let old {
            publish("question.resolved", payload: ["requestId": old.requestID, "sessionId": old.sessionID])
        }
    }

    /// - Input: `loading` — новое значение флага генерации.
    /// - Output: нет — публикует started/stopped при переходе.
    /// - What: diff против последнего виденного значения; сравнение и запись —
    ///   одна секция.
    /// - Dependencies: `Mutex`.
    package func loadingChanged(_ loading: Bool) {
        let changed = watch.withLock { watch -> Bool in
            guard watch.loading != loading else { return false }
            watch.loading = loading
            return true
        }
        guard changed else { return }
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

    /// - Input: `box` — ожидающий запрос.
    /// - Output: нет — продолжение возобновлено ровно один раз.
    /// - What: снимает waiter из списка и отдаёт ему актуальный срез буфера.
    /// - Dependencies: `Mutex`, `WaiterBox.take`.
    private func finish(_ box: WaiterBox) {
        let slice = core.withLock { core -> [Event] in
            core.waiters.removeAll { $0 === box }
            return core.buffer.filter { $0.seq > box.seq }
        }
        box.take()?.resume(returning: slice)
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
