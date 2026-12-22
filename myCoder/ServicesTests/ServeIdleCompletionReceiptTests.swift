import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage

@MainActor
@Suite("Serve idle completion owns its assistant row and attempt")
struct ServeIdleCompletionReceiptTests {
    @MainActor
    private final class Fixture {
        let phases = TurnPhaseCenter()
        let store = MessageStore(streamingWriter: StreamingMessageWriter(write: { _, _ in },
                                                                          schedule: { _, _ in }),
                                 bridge: DatabaseBridge(db: .createInMemory()))
        let turn: TurnPhaseCenter.Turn

        init(message: Message?) {
            store.currentSessionID = "neighbor"
            if let message {
                store.feeds["owner"] = .init(detachedStreaming: [message])
            }
            store.feeds["neighbor"] = .init(messages: [
                Message(id: "shared-id", role: .assistant, content: "Neighbor", isStreaming: true),
            ])
            turn = phases.begin(sessionID: "owner", assistantID: "shared-id")
            phases.move(to: .requesting, for: turn)
        }

        var original: Message? { store.feeds["owner"]?.detachedStreaming.first }

        func complete() -> ServeIdleCompletionReceipt? {
            store.deliverServeIdleCompletion(for: turn, phases: phases, streamingText: "",
                                             completionText: "Task complete",
                                             finish: { phases.move(to: $1, for: $0) })
        }
    }

    @Test("A detached original row completes before terminal observation; same-ID neighbor stays active")
    func detectsOriginalCompletedBody() throws {
        let own = Message(id: "shared-id", role: .assistant, content: "Real answer", isStreaming: true)
        let fixture = Fixture(message: own)
        var completedRowSeen = false
        #expect(fixture.phases.observeTerminal(for: fixture.turn) { _ in
            completedRowSeen = fixture.original?.isFinished == true
        })
        let result = try #require(fixture.complete())
        #expect(completedRowSeen)
        #expect(result.phase == .finished)
        #expect(result.isEmptyResponse == false)
        #expect(fixture.original?.content == "Real answer")
        #expect(fixture.store.messages(in: "neighbor").first?.isStreaming == true)
    }

    @Test("Empty placeholder provenance is evaluated from the original, not the neighboring body")
    func reportsEmptyOnlyForOwner() throws {
        var own = Message(id: "shared-id", role: .assistant, content: "", isStreaming: true)
        own.setServeThinkingPlaceholder("Thinking…")
        let fixture = Fixture(message: own)
        let result = try #require(fixture.complete())
        let explanation = ProviderResponseValidationLogic.emptyCompletionMessage
        #expect(result.phase == .failed(reason: explanation))
        #expect(result.isEmptyResponse == true)
        #expect(fixture.original?.content == explanation)
        #expect(fixture.store.messages(in: "neighbor").first?.content == "Neighbor")
    }

    @Test("Missing owning row retires its own phase without a positive delivery receipt")
    func missingOwnerIsNotACompletion() throws {
        let fixture = Fixture(message: nil)
        let result = try #require(fixture.complete())
        #expect(result.phase == .failed(reason: "Serve completion reply is unavailable."))
        #expect(result.isEmptyResponse == nil)
        #expect(fixture.store.messages(in: "neighbor").first?.isStreaming == true)
    }

    @Test("A terminal observer starts a successor before the panel can handle the old result")
    func successorVetoesOldPresentation() {
        let own = Message(id: "shared-id", role: .assistant, content: "Real answer", isStreaming: true)
        let fixture = Fixture(message: own)
        #expect(fixture.phases.observeTerminal(for: fixture.turn) { _ in
            _ = fixture.phases.begin(sessionID: "owner", assistantID: "shared-id")
        })
        #expect(fixture.complete() == nil)
        #expect(fixture.phases.phase(for: "owner") == .preparing)
        #expect(fixture.original?.isFinished == true)
    }
}
