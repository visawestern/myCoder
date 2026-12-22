import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// P6: automatic text must not replace a user's still-unsent composer draft
/// or disappear when the preceding turn is compiling context.
@MainActor
@Suite("Automatic send queue admission")
struct AutomaticSendQueueTests {
    @Test("During context preparation the automatic text waits in the original chat")
    func queuesInsteadOfTouchingComposer() throws {
        let queue = MessageQueue()
        queue.setOnProcess { _ in Issue.record("The automatic message was sent prematurely") }

        queue.admitAutomaticSend(
            "Open the next step", isCompilingContext: true, mode: .plan,
            currentSessionID: "owning-chat", selectedSessionID: "different-chat",
            sendNow: { _ in Issue.record("Immediate send would replace the current draft") }
        )

        let queued = try #require(queue.pendingMessages.first)
        #expect(queue.pendingMessages.count == 1)
        #expect(queued.text == "Open the next step")
        #expect(queued.sessionID == "owning-chat")
        #expect(queued.type == .plan)
        #expect(queued.files.isEmpty && queued.images.isEmpty)

        var sent: [QueuedMessage] = []
        queue.setOnProcess { sent.append($0) }
        queue.processNext()
        queue.processNext()
        #expect(sent.map(\.id) == [queued.id])
        #expect(sent.map(\.sessionID) == ["owning-chat"])
        #expect(queue.pendingMessages.isEmpty)
    }

    @Test("Before history binds a current chat, waiting uses the selected chat")
    func selectedChatFallback() throws {
        let queue = MessageQueue()
        queue.admitAutomaticSend(
            "Continue", isCompilingContext: true, mode: .compose,
            currentSessionID: nil, selectedSessionID: "selected",
            sendNow: { _ in Issue.record("The waiting path must not send immediately") }
        )
        let waiting = try #require(queue.pendingMessages.first)
        #expect(waiting.sessionID == "selected")
        #expect(waiting.type == .compose)
    }

    @Test("After context preparation, only the new automatic text is passed to immediate send")
    func idleSendsWithoutChangingQueue() throws {
        let queue = MessageQueue()
        queue.enqueue(text: "Prior chat's pending item", type: .plan, sessionID: "prior-chat")
        let alreadyWaiting = try #require(queue.pendingMessages.first)
        var forwarded: [String] = []

        queue.admitAutomaticSend(
            "Run the next check", isCompilingContext: false, mode: .build,
            currentSessionID: "current", selectedSessionID: "current",
            sendNow: { forwarded.append($0) }
        )

        #expect(forwarded == ["Run the next check"])
        #expect(queue.pendingMessages.map(\.id) == [alreadyWaiting.id])
    }
}
