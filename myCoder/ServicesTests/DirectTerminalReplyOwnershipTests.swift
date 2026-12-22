import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Direct OpenAI reply settlement preserves exact attempt ownership")
struct DirectTerminalReplyOwnershipTests {
    private struct Write: Equatable {
        let chat: String
        let body: String
        let finished: Bool
        let interrupted: Bool
    }

    @MainActor
    private final class Fixture {
        private final class RecordedWrites {
            var values: [Write] = []
        }

        private let recorded = RecordedWrites()
        let phases = TurnPhaseCenter()
        let store: MessageStore
        let owner: TurnPhaseCenter.Turn
        let other: TurnPhaseCenter.Turn

        var writes: [Write] { recorded.values }

        init(visible: String = "other", detached: Bool = false) {
            let recorded = self.recorded
            store = MessageStore(streamingWriter: StreamingMessageWriter(
                write: { row, chat in
                    recorded.values.append(Write(chat: chat, body: row.content, finished: row.isFinished,
                                                 interrupted: row.wasInterrupted))
                },
                schedule: { _, _ in Issue.record("Terminal rows should not need delayed persistence") }
            ))
            owner = phases.begin(sessionID: "owner", assistantID: "same")
            other = phases.begin(sessionID: "other", assistantID: "same")
            phases.move(to: .requesting, for: owner)
            phases.move(to: .requesting, for: other)
            store.currentSessionID = visible
            let row = Message(id: "same", role: .assistant, content: "own partial", isStreaming: true)
            store.feeds["owner"] = detached ? .init(detachedStreaming: [row]) : .init(messages: [row])
            store.feeds["other"] = .init(messages: [
                Message(id: "same", role: .assistant, content: "foreign draft", isStreaming: true),
            ])
        }

        var foreignContent: String? { store.feeds["other"]?.messages.first?.content }
    }

    @Test("Stop commits only the captured chat before same-ID retry", arguments: [false, true])
    func stoppedTurnIsScoped(detached: Bool) {
        let fixture = Fixture(detached: detached)
        var next: TurnPhaseCenter.Turn?
        let installed = fixture.phases.observeTerminal(for: fixture.owner) { phase in
            #expect(phase == .cancelled)
            #expect(fixture.writes.first?.interrupted == true)
            next = fixture.phases.begin(sessionID: "owner", assistantID: "same")
        }
        #expect(installed)
        let retained = fixture.store.stopAssistantReply(
            for: fixture.owner, phases: fixture.phases, streamingText: "own partial", placeholder: "Stopped",
            finish: { fixture.phases.move(to: .cancelled, for: $0) })
        #expect(!retained)
        #expect(next != nil)
        #expect(fixture.writes.map(\.chat) == ["owner"])
        #expect(fixture.foreignContent == "foreign draft")
        #expect(fixture.phases.isActive(fixture.other))
        #expect(fixture.phases.turn(for: "owner") == next)
    }

    @Test("Failure releases its own phase only after writing the terminal row", arguments: [false, true])
    func terminalFailureWritesBeforeObservers(detached: Bool) {
        let fixture = Fixture(detached: detached)
        let terminal = TurnPhase.failed(reason: "synthetic exhausted retry")
        let retryAt = Date(timeIntervalSince1970: 42)
        #expect(fixture.phases.receive(.retryWaiting(attempt: 3, until: retryAt), for: fixture.owner))
        #expect(fixture.phases.phase(for: "owner") == .retrying(attempt: 3, at: retryAt))
        var observed = false
        #expect(fixture.phases.observeTerminal(for: fixture.owner) { phase in
            observed = phase == terminal && fixture.writes.map(\.body) == ["bounded error"]
        })

        #expect(fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases,
            finish: { fixture.phases.move(to: terminal, for: $0) }
        ) { row in row.content = "bounded error" })
        #expect(observed)
        #expect(fixture.writes == [Write(chat: "owner", body: "bounded error", finished: true, interrupted: false)])
        #expect(fixture.phases.phase(for: "owner") == terminal)
        #expect(fixture.foreignContent == "foreign draft")
        #expect(fixture.phases.isActive(fixture.other))
    }

    @Test("Old cancellation cannot overwrite a same-row retry started by the finish observer")
    func cancelledCompletionNeverWritesAfterSameIDRetryStarts() throws {
        let fixture = Fixture()
        var successor: TurnPhaseCenter.Turn?
        let installed = fixture.phases.observeTerminal(for: fixture.owner) { phase in
            #expect(phase == .cancelled)
            #expect(fixture.writes.map(\.body) == ["own partial"])
            let next = fixture.phases.begin(sessionID: "owner", assistantID: "same")
            successor = next
            #expect(fixture.store.updateLiveAssistantReply(for: next, phases: fixture.phases) {
                $0.beginRetry(isStreaming: false)
                $0.content = "new attempt"
            })
        }
        #expect(installed)

        #expect(!fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases,
            finish: { fixture.phases.move(to: .cancelled, for: $0) }
        ) { $0.finishInterrupted() })
        let next = try #require(successor)
        #expect(fixture.phases.isActive(next))
        #expect(fixture.writes == [
            Write(chat: "owner", body: "own partial", finished: true, interrupted: true),
            Write(chat: "owner", body: "new attempt", finished: false, interrupted: false),
        ])
        #expect(fixture.store.feeds["owner"]?.messages.first?.content == "new attempt")
        #expect(fixture.foreignContent == "foreign draft")
    }

    @Test("A successor installed after the phase transition still invalidates the delivery receipt")
    func rechecksAfterTheFinisherSideEffects() {
        let fixture = Fixture()
        let delivered = fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases, finish: { turn in
                let accepted = fixture.phases.move(to: .failed(reason: "fixture"), for: turn)
                // The UI finisher can publish status separately after the
                // phase center accepted the transition.
                _ = fixture.phases.begin(sessionID: "owner", assistantID: "same")
                return accepted
            }
        ) { $0.content = "old attempt stopped" }
        #expect(!delivered)
        #expect(fixture.phases.phase(for: "owner") == .preparing)
        #expect(fixture.writes.map(\.body) == ["old attempt stopped"])
    }

    @Test("Synchronous row publication may retire the attempt before the failure write")
    func replacingDuringRowPublicationPreventsStaleTerminalWrite() {
        let fixture = Fixture(visible: "owner", detached: true)
        var replacement: TurnPhaseCenter.Turn?
        let change = fixture.store.objectWillChange.sink { _ in
            if replacement == nil {
                replacement = fixture.phases.begin(sessionID: "owner", assistantID: "same")
            }
        }
        defer { change.cancel() }

        #expect(!fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases, finish: { _ in
                Issue.record("A lost attempt may not publish a terminal phase")
                return false
            }
        ) { _ in Issue.record("A lost attempt may not write the assistant row") })
        #expect(fixture.writes.isEmpty)
        #expect(fixture.store.feeds["owner"]?.detachedStreaming.first?.content == "own partial")
        #expect(replacement.map { fixture.phases.isActive($0) } == true)
    }

    @Test("Role writer stores only its own reply without retiring the parent turn")
    func roleWriterLeavesItsTurnLive() {
        let fixture = Fixture(detached: true)
        #expect(fixture.store.updateLiveAssistantReply(for: fixture.owner, phases: fixture.phases) { row in
            row.content = "role result"
            row.setStreaming(false)
            row.isFinished = true
        })
        #expect(fixture.writes == [Write(chat: "owner", body: "role result", finished: true, interrupted: false)])
        #expect(fixture.phases.phase(for: "owner") == .requesting)
        #expect(fixture.foreignContent == "foreign draft")
    }
}
