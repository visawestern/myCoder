import Foundation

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
    /// Ожидаемая задача, породившая эту отправку (inline-директива
    /// оркестратора, F-ET-5): по ней queuedInline переводится в done при
    /// фактической обработке, а после рестарта переоценивается в очередь.
    package let expectedTaskID: UUID?

    package init(text: String, files: [FileInfo], images: [ClipboardImage], type: MessageType,
         sessionID: String?, expectedTaskID: UUID? = nil) {
        self.text = text
        self.files = files
        self.images = images
        self.type = type
        self.sessionID = sessionID
        self.expectedTaskID = expectedTaskID
    }
}

package class MessageQueue: ObservableObject {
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
    
    package func enqueue(
        text: String,
        files: [FileInfo] = [],
        images: [ClipboardImage] = [],
        type: MessageType,
        sessionID: String? = nil,
        expectedTaskID: UUID? = nil
    ) {
        let msg = QueuedMessage(
            text: text,
            files: files,
            images: images,
            type: type,
            sessionID: sessionID,
            expectedTaskID: expectedTaskID
        )
        pendingMessages.append(msg)
    }
    
    package func processNext() {
        guard !isPaused, let handler = onProcess, let first = pendingMessages.first else { return }
        pendingMessages.removeFirst()
        handler(first)
    }

    package func pause() {
        isPaused = true
    }

    package func resume() {
        isPaused = false
    }

    @discardableResult
    package func remove(id: UUID) -> QueuedMessage? {
        guard let index = pendingMessages.firstIndex(where: { $0.id == id }) else { return nil }
        return pendingMessages.remove(at: index)
    }
    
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

    package func cancelAll() {
        let removed = pendingMessages
        pendingMessages.removeAll()
        removed.forEach { onDiscard?($0) }
    }
}
