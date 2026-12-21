import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Serve reply snapshots and metadata keep their original chat")
struct ServeReplySnapshotScopeTests {
    private struct Write: Equatable {
        let sessionID: String
        let id: String
        let serverID: String?
        let content: String
        let reasoning: String
        let finished: Bool
    }

    @MainActor
    private final class Fixture {
        private final class Recording {
            var writes: [Write] = []
        }

        private let recording = Recording()
        let store: MessageStore
        let phases = TurnPhaseCenter()
        let owner: TurnPhaseCenter.Turn

        var writes: [Write] { recording.writes }

        init(detached: Bool = false, visible: String = "b") {
            let recording = self.recording
            let writer = StreamingMessageWriter(write: { row, session in
                recording.writes.append(Write(sessionID: session, id: row.id, serverID: row.serverID,
                                              content: row.content, reasoning: row.reasoning, finished: row.isFinished))
            }, clock: { 100 }, schedule: { _, _ in })
            store = MessageStore(streamingWriter: writer)
            owner = phases.begin(sessionID: "a", assistantID: "same")
            _ = phases.begin(sessionID: "b", assistantID: "same")
            store.currentSessionID = visible
            let assistant = Message(id: "same", serverID: "alias-a0", role: .assistant, content: "old text",
                                    isStreaming: true, parts: [.text("old text"), .reasoning("old thinking")],
                                    reasoning: "old thinking")
            store.feeds["a"] = detached ? .init(detachedStreaming: [assistant]) : .init(messages: [assistant])
            store.feeds["b"] = .init(messages: [
                Message(id: "same", serverID: "alias-b", role: .assistant, content: "other chat", isStreaming: true)
            ])
        }
    }

    @Test(arguments: [false, true])
    func textAndReasoningSnapshotsUpdateOnlyTheirOwner(detached: Bool) throws {
        let f = Fixture(detached: detached)
        _ = try #require(f.store.applyServeTextSnapshot("new text", reasoning: false, for: f.owner, phases: f.phases))
        let current = try #require(f.store.applyServeTextSnapshot("new thinking", reasoning: true,
                                                                  for: f.owner, phases: f.phases))
        f.store.streamingWriter.flushAll()

        #expect(current.parts.contains { if case .text("new text") = $0 { return true }; return false })
        #expect(current.parts.contains { if case .reasoning("new thinking") = $0 { return true }; return false })
        #expect(f.writes.map(\.sessionID) == ["a", "a"])
        #expect(f.writes.last?.content == "new text")
        #expect(f.writes.last?.reasoning == "new thinking")
        #expect(f.store.messages.first?.content == "other chat")
        #expect(f.store.messages.first?.reasoning.isEmpty == true)
    }

    @Test(arguments: [false, true])
    func aliasAndProviderFinishWriteExactlyOneOwningRow(detached: Bool) {
        let f = Fixture(detached: detached)

        #expect(f.store.applyServeMessageMetadata(serverID: "new-alias", finished: true, for: f.owner, phases: f.phases))

        #expect(f.writes == [Write(sessionID: "a", id: "same", serverID: "new-alias", content: "old text",
                                   reasoning: "old thinking", finished: true)])
        #expect(f.store.messages.first?.serverID == "alias-b")
        #expect(f.store.messages.first?.isStreaming == true)
        #expect(f.phases.isActive(f.owner))
    }

    @Test func emptyRowStaysEmptyUntilAnOwningTextEvent() {
        let f = Fixture()
        f.store.feeds["a"] = .init(messages: [Message(id: "same", role: .assistant, content: "", isStreaming: true)])

        #expect(f.store.applyServeMessageMetadata(serverID: "real-alias", finished: false, for: f.owner, phases: f.phases))
        #expect(f.writes.first?.content.isEmpty == true)
        #expect(f.writes.first?.finished == false)
        #expect(f.store.applyServeMessageMetadata(serverID: "same", finished: false, for: f.owner, phases: f.phases) == false)
        #expect(f.store.applyServeMessageMetadata(serverID: "", finished: true, for: f.owner, phases: f.phases) == false)
        #expect(f.writes.count == 1)
    }

    @Test(arguments: [false, true], [false, true])
    func oldTurnCannotWriteBeforeOrAfterPublication(metadata: Bool, duringPublication: Bool) {
        let f = Fixture(visible: "a")
        var didRetire = false
        let renew = {
            didRetire = true
            _ = f.phases.begin(sessionID: "a", assistantID: "same")
        }
        let subscription = f.store.objectWillChange.sink { _ in
            if duringPublication && !didRetire { renew() }
        }
        defer { subscription.cancel() }

        if !duringPublication { renew() }
        if metadata {
            #expect(!f.store.applyServeMessageMetadata(serverID: "retired-alias", finished: true,
                                                        for: f.owner, phases: f.phases))
        } else {
            #expect(f.store.applyServeTextSnapshot("retired text", reasoning: false, for: f.owner, phases: f.phases) == nil)
        }

        #expect(didRetire)
        #expect(f.writes.isEmpty)
        #expect(f.store.messages.first?.content == "old text")
        #expect(f.store.messages.first?.serverID == "alias-a0")
        #expect(f.store.feeds["b"]?.messages.first?.serverID == "alias-b")
    }
}
