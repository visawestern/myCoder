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

    @Test("inline expected tasks complete on process and requeue after relaunch (F-ET-5)")
    func inlineTaskLifecycleWiring() throws {
        let lifecycle = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Lifecycle.swift")
        #expect(lifecycle.contains("expectedTaskID"))
        let expected = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+ExpectedTasks.swift")
        #expect(expected.contains("queuedInline"))
        #expect(expected.contains("expectedTaskID: task.id"))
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

    @Test("Force-send, редактирование и снятие директивы закрывают её задачу (P1)")
    func queuedDirectiveIsSettledOnEveryExit() throws {
        let send = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Send.swift")
        #expect(send.contains("settleQueuedDirective(queued, as: .done)"))
        #expect(send.contains("settleQueuedDirective(queued, as: .cancelled)"))
        let lifecycle = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Lifecycle.swift")
        #expect(lifecycle.contains("messageQueue.setOnDiscard"))
        // Задача закрывается ДО Stop: Stop переоценивает очередь директив.
        let force = send.components(separatedBy: "func forceSendQueued").last ?? ""
        let settle = force.range(of: "settleQueuedDirective")
        let stop = force.range(of: "stopGeneration(cancelQueued: false)")
        #expect(settle != nil && stop != nil && settle!.lowerBound < stop!.lowerBound)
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