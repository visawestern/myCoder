import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("An accepted ordinary terminal checkpoint wins later Task cancellation")
struct OrdinaryWireCommitCancellationTests {
    private struct NoTools: TurnToolExecuting, TurnApprovalGate {
        func execute(_ call: WebToolCall) async -> String {
            Issue.record("An ordinary final answer must not run a tool")
            return ""
        }
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            Issue.record("No tool approval was expected")
            return .deny(reason: "unexpected")
        }
    }

    private actor OneRequest: ChatTransport {
        private(set) var dispatches = 0
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            dispatches += 1
            return AsyncThrowingStream { continuation in
                continuation.yield(.requestStarted)
                continuation.yield(.text("actually completed text"))
                continuation.yield(.finish(reason: "stop"))
                continuation.finish()
            }
        }
    }

    private actor AcceptedTerminal {
        private(set) var committed: [OrdinaryWireTurnCapture.Checkpoint] = []
        func checkpoint(_ receipt: OrdinaryWireTurnCapture.Checkpoint) {
            #expect(receipt.previousRevision == committed.last?.revision)
            #expect(receipt.revision == (committed.last?.revision ?? -1) + 1)
            committed.append(receipt)
            // At this point the trusted fixture's append is committed. The
            // exact real owner callback may likewise return after task cancel.
            // A later cancellation cannot revoke an already accepted write.
            if receipt.turn.state == .completed { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }

    private actor Presentation {
        private(set) var terminalCount = 0
        func observe(_ event: TurnEvent) {
            if case .finished = event { terminalCount += 1 }
        }
    }

    @Test("Successful durable completed receipt returns the final answer and emits one finish despite concurrent Task cancel")
    func durableTerminalWins() async throws {
        let user = OrdinaryWireHistory.CurrentUser(sessionID: "session", rowID: "user", content: .init("ask"))
        let owner = OrdinaryWireHistory.Owner(sessionID: user.sessionID, userID: user.rowID,
                                               assistantID: "assistant", attemptID: UUID())
        let transport = OneRequest()
        let log = AcceptedTerminal()
        let presentation = Presentation()
        let capture = OrdinaryWireTurnCapture(owner: owner, currentUser: user, checkpoint: {
            await log.checkpoint($0)
        })
        let noTools = NoTools()
        let engine = TurnEngine(transport: transport, executor: noTools, approvals: noTools)
        let request = TurnRequest(messages: [.init(role: "user", content: "ask")], model: "synthetic")
        let task = Task {
            try await engine.run(request, historyCapture: capture) { await presentation.observe($0) }
        }
        #expect(try await task.value == .finalAnswer)
        #expect(task.isCancelled)
        #expect(await transport.dispatches == 1)
        #expect(await presentation.terminalCount == 1)
        let writes = await log.committed
        #expect(writes.map(\.revision) == [0, 1, 2])
        #expect(writes.map { $0.turn.state } == [.inFlight, .inFlight, .completed])
        let final = try #require(writes.last?.turn)
        #expect(final.owner.attemptID == owner.attemptID && final.events.count == 2)
        guard case .assistant(let answer) = final.events.last?.event else {
            Issue.record("Missing the actually completed answer")
            return
        }
        #expect(answer.text == "actually completed text")
    }
}
