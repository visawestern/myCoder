import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
package struct QueuedMessage: Identifiable {
    package let id = UUID()
    package let text: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package let type: MessageType
    /// Chat the message was queued in. A queued send must land in that chat
    /// even if the user opened another one before it started.
    package let sessionID: String?
    /// При переносе того же сообщения в очередь отметка не сбрасывается.
    package let queuedSince: TurnTimeline.QueueStart
    /// Ожидаемая задача, породившая эту отправку (inline-директива
    /// оркестратора, F-ET-5): по ней queuedInline переводится в done при
    /// фактической обработке, а после рестарта переоценивается в очередь.
    package let expectedTaskID: UUID?

    package init(text: String, files: [FileInfo], images: [ClipboardImage], type: MessageType,
         sessionID: String?, expectedTaskID: UUID? = nil,
         queuedSince: TurnTimeline.QueueStart = .init()) {
        self.text = text
        self.files = files
        self.images = images
        self.type = type
        self.sessionID = sessionID
        self.expectedTaskID = expectedTaskID
        self.queuedSince = queuedSince
    }
}

package class MessageQueue: ObservableObject {
    /// - Input: persisted tasks of the selected session and its message type.
    /// - Output: whether at least one lost inline directive was restored.
    /// - What: rebuilds the in-memory queue once per task, retaining attachments.
    /// - Dependencies: ExpectedTask and enqueue.
    package func restoreInline(_ tasks: [ExpectedTask], type: MessageType) -> Bool {
        var restored = false
        for task in tasks where task.status == .queuedInline {
            guard !pendingMessages.contains(where: { $0.expectedTaskID == task.id }) else { continue }
            enqueue(text: task.text, files: task.files, images: task.images, type: type,
                    sessionID: task.sessionID, expectedTaskID: task.id)
            restored = true
        }
        return restored
    }

    @Published package var pendingMessages: [QueuedMessage] = []
    /// While paused, completions do not auto-drain the queue. Force-send uses
    /// this so the interrupted turn cannot start the next item concurrently.
    @Published package private(set) var isPaused = false

    private var onProcess: ((QueuedMessage) -> Void)?
    /// P1 (ревью 2026-12-13): сообщение ушло из очереди БЕЗ отправки
    /// (крестик на карточке, Stop). Владелец закрывает по нему ожидаемую
    /// задачу директивы, иначе она остаётся `queuedInline` и при следующей
    /// переоценке встаёт в очередь снова.
    private var onDiscard: ((QueuedMessage) -> Void)?
    
    package init() {}
    
    package var isEmpty: Bool {
        pendingMessages.isEmpty
    }
    
    /// - Input: обработчик.
    /// - Output: нет.
    /// - What: сохраняет колбэк обработки очереди.
    /// - Dependencies: `onProcess`.
    package func setOnProcess(_ handler: @escaping (QueuedMessage) -> Void) {
        onProcess = handler
    }

    /// Подписка на сообщения, снятые из очереди без отправки.
    ///
    /// - Input: обработчик снятого сообщения.
    /// - Output: нет.
    /// - What: вызывается из `cancelPending(at:)` и `cancelAll()` для каждого
    ///   снятого сообщения; `remove(id:)` его не вызывает — там вызывающий
    ///   сам решает, отправлено сообщение (force-send) или ушло в редактор.
    /// - Dependencies: нет.
    package func setOnDiscard(_ handler: @escaping (QueuedMessage) -> Void) {
        onDiscard = handler
    }
    
    /// - Input: текст, файлы, изображения, тип, id сессии и ожидаемой задачи, время постановки.
    /// - Output: нет.
    /// - What: создаёт QueuedMessage и кладёт его в очередь.
    /// - Dependencies: `QueuedMessage`, `pendingMessages`.
    package func enqueue(
        text: String,
        files: [FileInfo] = [],
        images: [ClipboardImage] = [],
        type: MessageType,
        sessionID: String? = nil,
        expectedTaskID: UUID? = nil,
        queuedSince: TurnTimeline.QueueStart = .init()
    ) {
        let msg = QueuedMessage(
            text: text,
            files: files,
            images: images,
            type: type,
            sessionID: sessionID,
            expectedTaskID: expectedTaskID,
            queuedSince: queuedSince
        )
        pendingMessages.append(msg)
    }
    
    /// - Input: automatic text, preparation state, mode, plausible owners and the immediate-send callback.
    /// - Output: none.
    /// - What: while another turn prepares, queue only the automatic text in its own chat; otherwise send it now.
    /// - Dependencies: `enqueue`, `MessageType`.
    @MainActor
    package func admitAutomaticSend(
        _ text: String,
        isCompilingContext: Bool,
        mode: AgentMode,
        currentSessionID: String?,
        selectedSessionID: String?,
        sendNow: @MainActor (String) -> Void
    ) {
        if isCompilingContext {
            enqueue(
                text: text, type: MessageType(from: mode),
                sessionID: currentSessionID ?? selectedSessionID
            )
            return
        }
        sendNow(text)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: зовёт обработчик для первого сообщения, если очередь не на паузе.
    /// - Dependencies: `onProcess`, `pendingMessages`, `isPaused`.
    package func processNext() {
        guard !isPaused, let handler = onProcess, let first = pendingMessages.first else { return }
        pendingMessages.removeFirst()
        handler(first)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит очередь на паузу.
    /// - Dependencies: `isPaused`.
    package func pause() {
        isPaused = true
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: снимает паузу.
    /// - Dependencies: `isPaused`.
    package func resume() {
        isPaused = false
    }

    @discardableResult
    /// - Input: id.
    /// - Output: удалённое сообщение или nil.
    /// - What: удаляет по id.
    /// - Dependencies: `pendingMessages`.
    package func remove(id: UUID) -> QueuedMessage? {
        guard let index = pendingMessages.firstIndex(where: { $0.id == id }) else { return nil }
        return pendingMessages.remove(at: index)
    }
    
    /// - Input: индекс.
    /// - Output: нет.
    /// - What: удаляет по индексу и уведомляет onDiscard.
    /// - Dependencies: `pendingMessages`, `onDiscard`.
    package func cancelPending(at index: Int) {
        guard index >= 0 && index < pendingMessages.count else { return }
        let removed = pendingMessages.remove(at: index)
        onDiscard?(removed)
    }
    
    /// Снять сообщение очереди по id (крестик на карточке).
    ///
    /// - Input: id сообщения.
    /// - Output: нет; неизвестный id — без изменений.
    /// - What: ревью 2026-12-13. Карточки снимали сообщение по индексу,
    ///   запомненному при отрисовке; если очередь успевала сдвинуться (первое
    ///   сообщение ушло в работу), крестик снимал соседнее сообщение.
    /// - Dependencies: `onDiscard`.
    package func cancelPending(id: UUID) {
        guard let removed = remove(id: id) else { return }
        onDiscard?(removed)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает очередь и уведомляет onDiscard по каждому.
    /// - Dependencies: `pendingMessages`, `onDiscard`.
    package func cancelAll() {
        let removed = pendingMessages
        pendingMessages.removeAll()
        removed.forEach { onDiscard?($0) }
    }
}

extension ExpectedTaskStore {
    /// Закрыть ожидаемую задачу, чья директива ушла из очереди.
    ///
    /// - Input: снятое сообщение очереди; итоговый статус (`.done` — ушло
    ///   на отправку вне очереди, `.cancelled` — снято или перенесено в
    ///   редактор).
    /// - Output: нет.
    /// - What: P1 (ревью 2026-12-13). Force-send, крестик, Stop и
    ///   «Редактировать» убирали директиву из очереди, но задача оставалась
    ///   `queuedInline`; `reevaluateDeferredExpectedTasks` (он вызывается и
    ///   из Stop) ставил её в очередь снова — директива уходила второй раз.
    /// - Dependencies: `ExpectedTaskStore`, `ExpectedTaskStatusLogic`.
    @MainActor
    package func settleQueuedDirective(_ queued: QueuedMessage, as status: ExpectedTask.Status) {
        guard let taskID = queued.expectedTaskID,
              let sessionID = queued.sessionID
                ?? self.task(id: taskID)?.sessionID else { return }
        self.update(id: taskID, sessionID: sessionID) { stored in
            _ = ExpectedTaskStatusLogic.transition(&stored, to: status)
        }
    }
}

extension MessageQueue {
    /// - Input: queued ID, directive store and callback to interrupt the previous turn.
    /// - Output: false if the message has already left the queue.
    /// - What: finish the directive before Stop can restore pending messages.
    /// - Dependencies: ExpectedTaskStore, remove and pause.
    @MainActor
    package func beginForcedSend(id: UUID, store: ExpectedTaskStore, stop: () -> Void) -> Bool {
        guard pendingMessages.contains(where: { $0.id == id }) else { return false }
        pause()
        guard let queued = remove(id: id) else { return false }
        store.settleQueuedDirective(queued, as: .done)
        stop()
        return true
    }
}
