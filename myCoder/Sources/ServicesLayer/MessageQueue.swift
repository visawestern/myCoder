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
