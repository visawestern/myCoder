import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Покрытие `MessageQueue` + `QueuedMessage`: очередь отложенных отправок —
/// enqueue (все поля, порядок FIFO, sessionID для чужого чата), processNext
/// (FIFO + хендлер, без хендлера — no-op, пустая — no-op, на паузе — no-op),
/// pause/resume (после resume обработка идёт), remove (есть/нет в очереди),
/// cancelPending(at:) (валидный/за пределами/отрицательный индекс),
/// cancelAll, isEmpty.
@MainActor
@Suite("MessageQueue — очередь отложенных отправок")
struct MessageQueueTests {

    @Test("queued expected-task id survives enqueue (F-ET-5)")
    func expectedTaskIDRoundTrips() {
        let queue = MessageQueue()
        let taskID = UUID()
        queue.enqueue(text: "do it", type: .build, sessionID: "s1", expectedTaskID: taskID)
        #expect(queue.pendingMessages.first?.expectedTaskID == taskID)
    }

    @Test("Повторное открытие чата восстанавливает только потерянные директивы без дублей")
    func inlineTaskLifecycle() throws {
        let task = ExpectedTask(sessionID: "s1", text: "do it", status: .queuedInline)
        let done = ExpectedTask(sessionID: "s1", text: "old", status: .done)
        let queue = MessageQueue()
        #expect(queue.restoreInline([done, task, task], type: .build))
        #expect(!queue.restoreInline([task], type: .build))
        #expect(queue.pendingMessages.count == 1)
        var processed: QueuedMessage?
        queue.setOnProcess { processed = $0 }
        queue.processNext()
        let sent = try #require(processed)
        #expect(sent.expectedTaskID == task.id)
        #expect(sent.sessionID == task.sessionID)
        #expect(sent.text == task.text)
        #expect(queue.isEmpty)
    }

    @Test("Снятые без отправки сообщения уходят в onDiscard (P1, ревью 2026-12-13)")
    func discardedMessagesReachOnDiscard() {
        let queue = MessageQueue()
        var discarded: [String] = []
        queue.setOnDiscard { discarded.append($0.text) }
        queue.enqueue(text: "a", type: .build, sessionID: "s1", expectedTaskID: UUID())
        queue.enqueue(text: "b", type: .build, sessionID: "s1")
        queue.enqueue(text: "c", type: .build, sessionID: "s1")
        queue.cancelPending(at: 1)
        #expect(discarded == ["b"])
        queue.cancelPending(at: 9)
        #expect(discarded == ["b"])
        _ = queue.remove(id: queue.pendingMessages[0].id)
        #expect(discarded == ["b"], "remove(id:) решает вызывающий: force-send или редактор")
        queue.enqueue(text: "d", type: .build, sessionID: "s1")
        queue.cancelPending(id: queue.pendingMessages.last!.id)
        #expect(discarded == ["b", "d"])
        queue.cancelPending(id: UUID())
        #expect(discarded == ["b", "d"])
        queue.cancelAll()
        #expect(discarded == ["b", "d", "c"])
        #expect(queue.isEmpty)
    }

    @Test("Force-send закрывает директиву до Stop, повтор и отмена не создают дублей")
    func queuedDirectiveIsSettledOnEveryExit() throws {
        let db = DatabaseManager(inMemory: true)
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: "s1", projectId: "p1", title: "Chat", directory: "/tmp/p1")
        let bridge = DatabaseBridge(db: db)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let queue = MessageQueue()
        let sent = ExpectedTask(sessionID: "s1", text: "first", status: .queuedInline)
        let cancelled = ExpectedTask(sessionID: "s1", text: "last", status: .queuedInline)
        store.add(sent)
        store.add(cancelled)
        #expect(queue.restoreInline([sent, cancelled], type: .build))
        let id = try #require(queue.pendingMessages.first?.id)
        var stops = 0
        let started = queue.beginForcedSend(id: id, store: store) {
            stops += 1
            #expect(queue.isPaused)
            #expect(store.task(id: sent.id)?.status == .done)
            #expect(!queue.restoreInline(store.tasks(for: "s1"), type: .build))
        }
        #expect(started)
        let repeated = queue.beginForcedSend(id: id, store: store) { stops += 1 }
        #expect(!repeated)
        #expect(stops == 1)
        queue.setOnDiscard { store.settleQueuedDirective($0, as: .cancelled) }
        queue.cancelAll()
        let reopened = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        reopened.load(sessionID: "s1")
        #expect(reopened.task(id: sent.id)?.status == .done)
        #expect(reopened.task(id: cancelled.id)?.status == .cancelled)
        #expect(!queue.restoreInline(reopened.tasks(for: "s1"), type: .build))
    }

    private func makeQueue() -> MessageQueue { MessageQueue() }

    /// Минимальный валидный PNG (1×1) — ClipboardImage проверяет подпись.
    private func miniPNG() -> Data {
        Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82
        ])
    }

    private func enqueued(_ queue: MessageQueue, _ text: String,
                          type: MessageType = .build,
                          sessionID: String? = nil) -> QueuedMessage {
        queue.enqueue(text: text, type: type, sessionID: sessionID)
        return queue.pendingMessages.last!
    }

    // MARK: - state basics

    @Test("init: пустая очередь, не на паузе")
    func initialState() {
        let queue = makeQueue()
        #expect(queue.isEmpty)
        #expect(queue.pendingMessages.isEmpty)
        #expect(queue.isPaused == false)
    }

    @Test("enqueue: FIFO + все поля + sessionID чужого чата")
    func enqueueFields() {
        let queue = makeQueue()
        queue.enqueue(text: "первое", type: .build, sessionID: nil)
        queue.enqueue(text: "второе", files: [FileInfo(name: "a.txt", type: .swift, path: "/x")],
                      images: [ClipboardImage.from(imageData: miniPNG(), mimeType: "image/png")!],
                      type: .plan, sessionID: "other-chat")

        #expect(queue.pendingMessages.count == 2)
        #expect(queue.pendingMessages.map(\.text) == ["первое", "второе"])
        #expect(queue.pendingMessages[0].sessionID == nil)
        let second = queue.pendingMessages[1]
        #expect(second.sessionID == "other-chat",
                "отложенная отправка должна попасть в СВОИ чат")
        #expect(second.files.count == 1)
        #expect(second.images.count == 1)
        #expect(second.type == .plan)
        #expect(!second.id.uuidString.isEmpty)
        #expect(!queue.isEmpty)
    }

    // MARK: - processNext

    @Test("processNext: FIFO — хендлер получает первый, очередь сдвигается")
    func processNextFIFO() {
        let queue = makeQueue()
        queue.setOnProcess { _ in }
        _ = enqueued(queue, "первое")
        _ = enqueued(queue, "второе")

        var processed: [String] = []
        queue.setOnProcess { processed.append($0.text) }
        queue.processNext()
        queue.processNext()

        #expect(processed == ["первое", "второе"])
        #expect(queue.isEmpty)
    }

    @Test("processNext: без хендлера — no-op (очередь цела)")
    func processNextWithoutHandler() {
        let queue = makeQueue()
        _ = enqueued(queue, "текст")
        queue.processNext()
        #expect(queue.pendingMessages.count == 1, "без хендлера ничего не уходит")
    }

    @Test("processNext: пустая очередь — no-op")
    func processNextEmpty() {
        let queue = makeQueue()
        var calls = 0
        queue.setOnProcess { _ in calls += 1 }
        queue.processNext()
        #expect(calls == 0)
    }

    @Test("pause/resume: на паузе processNext — no-op; после resume — идёт")
    func pauseBlocksProcessing() {
        let queue = makeQueue()
        var processed: [String] = []
        queue.setOnProcess { processed.append($0.text) }
        _ = enqueued(queue, "отложено")

        queue.pause()
        #expect(queue.isPaused)
        queue.processNext()
        #expect(processed.isEmpty, "на паузе обработка не начинается")
        #expect(queue.pendingMessages.count == 1)

        queue.resume()
        queue.processNext()
        #expect(processed == ["отложено"])
    }

    // MARK: - remove / cancel

    @Test("remove:ById — удалённый элемент возвращается; чужой id — nil")
    func removeByID() {
        let queue = makeQueue()
        let first = enqueued(queue, "первое")
        _ = enqueued(queue, "второе")

        let removed = queue.remove(id: first.id)
        #expect(removed?.text == "первое")
        #expect(queue.pendingMessages.map(\.text) == ["второе"])
        #expect(queue.remove(id: first.id) == nil, "уже удалён — nil")
    }

    @Test("cancelPending(at): валидный индекс, границы и отрицательный")
    func cancelPendingAtIndex() {
        let queue = makeQueue()
        let a = enqueued(queue, "a")
        _ = enqueued(queue, "b")
        _ = a

        queue.cancelPending(at: 0)
        #expect(queue.pendingMessages.map(\.text) == ["b"])

        // Вне границ и отрицательный — no-op без падения.
        queue.cancelPending(at: 99)
        queue.cancelPending(at: -1)
        #expect(queue.pendingMessages.map(\.text) == ["b"])
    }

    @Test("cancelAll: очередь пустеет, isEmpty — true")
    func cancelAllEmpties() {
        let queue = makeQueue()
        _ = enqueued(queue, "a")
        _ = enqueued(queue, "b")
        queue.cancelAll()
        #expect(queue.isEmpty)
        #expect(queue.pendingMessages.isEmpty)
    }
}