import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Tool-routed terminal replies own their chat, row and attempt")
struct RoutedToolReplyOwnershipTests {
    private struct Write: Equatable {
        let chat: String
        let body: String
        let chips: [String]
        let finished: Bool

        init(row: Message, chat: String) {
            self.chat = chat
            body = row.content
            chips = row.parts.flatMap { part -> [String] in
                if case .routeInfo(let chips) = part { return chips }
                return []
            }
            finished = row.isFinished && !row.isStreaming
        }
    }

    @MainActor
    private final class Fixture {
        private final class Writes { var values: [Write] = [] }
        private let recorded = Writes()
        let phases = TurnPhaseCenter()
        let store: MessageStore
        let turn: TurnPhaseCenter.Turn
        let foreignTurn: TurnPhaseCenter.Turn

        let entry = TurnRouteJournalEntry(
            id: "node", sessionID: "owner", role: .planning,
            assignment: ModelAssignment(providerID: "fixture", modelID: "planner"),
            startedAt: Date(timeIntervalSince1970: 1), finishedAt: Date(timeIntervalSince1970: 2),
            inputArtifacts: [])

        var writes: [Write] { recorded.values }
        var own: Message? { store.feeds["owner"]?.detachedStreaming.first }
        var foreign: Message? { store.feeds["neighbor"]?.messages.first }

        init(visible: String = "neighbor", assistantID: String = "same") {
            let recorded = self.recorded
            store = MessageStore(streamingWriter: StreamingMessageWriter(
                write: { recorded.values.append(Write(row: $0, chat: $1)) },
                schedule: { _, _ in Issue.record("Terminal replies are not streaming writes") }))
            store.currentSessionID = visible
            var own = Message(id: assistantID, role: .assistant, content: "writer draft", isStreaming: true)
            own.parts = [.text("existing part"), .routeInfo(chips: ["old chip"])]
            store.feeds["owner"] = .init(detachedStreaming: [own])
            store.feeds["neighbor"] = .init(messages: [
                Message(id: assistantID, role: .assistant, content: "neighbor draft", isStreaming: true),
            ])
            turn = phases.begin(sessionID: "owner", assistantID: assistantID)
            foreignTurn = phases.begin(sessionID: "neighbor", assistantID: assistantID)
            phases.move(to: .requesting, for: turn)
            phases.move(to: .requesting, for: foreignTurn)
        }

        func deliver(messageID: String = "same", writerAnswered: Bool = false) -> Bool {
            store.deliverRoutedToolReply(
                for: turn, messageID: messageID, phases: phases, entries: [entry],
                text: "New route answer\n\n⏳ Running tools...", writerAnswered: writerAnswered,
                finish: { phases.move(to: .finished, for: $0) })
        }
    }

    @Test("Only the original detached row is committed before terminal observers run", arguments: [false, true])
    func updatesOriginalRow(writerAnswered: Bool) throws {
        let fixture = Fixture()
        let expected = writerAnswered ? "writer draft" : "New route answer"
        let chips = RoutedTurnLogic.chips(entries: [fixture.entry])
        var bodySeenAtTerminal: String?
        let observed = fixture.phases.observeTerminal(for: fixture.turn) { phase in
            #expect(phase == .finished)
            bodySeenAtTerminal = fixture.writes.first?.body
        }
        #expect(observed)

        #expect(fixture.deliver(writerAnswered: writerAnswered))
        #expect(bodySeenAtTerminal == expected)
        let write = try #require(fixture.writes.first)
        #expect(fixture.writes.count == 1)
        #expect(write.chat == "owner")
        #expect(write.body == expected)
        #expect(write.chips == chips)
        #expect(write.finished)
        let own = try #require(fixture.own)
        #expect(own.parts.count == 2)
        guard case .text(let text) = own.parts.first else {
            Issue.record("Final route chips replaced a non-route part")
            return
        }
        #expect(text == "existing part")
        #expect(fixture.foreign?.content == "neighbor draft")
        #expect(fixture.foreign?.isStreaming == true)
        #expect(fixture.phases.isActive(fixture.foreignTurn))
    }

    @Test("Captured first/correction refusal is committed to its exact failed row, not a foreign or blank reply",
          arguments: ["first", "correction"])
    func capturedWriterFailureTerminal(assistantID: String) throws {
        let fixture = Fixture(assistantID: assistantID)
        let refusal = RoutedToolTurnInput.capturedOwnerRefusal
        var bodyAtTerminal: String?
        let observed = fixture.phases.observeTerminal(for: fixture.turn) { phase in
            #expect(phase == .failed(reason: refusal))
            bodyAtTerminal = fixture.writes.last?.body
        }
        #expect(observed)
        #expect(fixture.store.deliverRoutedToolReply(for: fixture.turn, messageID: assistantID,
            phases: fixture.phases, entries: [], text: refusal, writerAnswered: false,
            finish: { fixture.phases.move(to: .failed(reason: refusal), for: $0) }))
        #expect(bodyAtTerminal == refusal)
        #expect(fixture.own?.content == refusal && fixture.own?.isFinished == true)
        #expect(fixture.foreign?.content == "neighbor draft" && fixture.phases.isActive(fixture.foreignTurn))
        #expect(!fixture.store.deliverRoutedToolReply(for: fixture.turn, messageID: assistantID,
            phases: fixture.phases, entries: [], text: refusal, writerAnswered: false,
            finish: { fixture.phases.move(to: .failed(reason: refusal), for: $0) }))
        #expect(fixture.writes.count == 1)
    }

    @Test("A terminal observer can start the next same-row attempt")
    func sameRowRetryKeepsOwnership() throws {
        let fixture = Fixture()
        var successor: TurnPhaseCenter.Turn?
        let observed = fixture.phases.observeTerminal(for: fixture.turn) { _ in
            let next = fixture.phases.begin(sessionID: "owner", assistantID: "same")
            successor = next
            let updated = fixture.store.updateLiveAssistantReply(for: next, phases: fixture.phases) {
                $0.beginRetry(isStreaming: false)
                $0.content = "next attempt"
            }
            #expect(updated)
        }
        #expect(observed)

        #expect(!fixture.deliver())
        #expect(fixture.writes.map(\.body) == ["New route answer", "next attempt"])
        #expect(fixture.own?.content == "next attempt")
        #expect(fixture.own?.isFinished == false)
        let next = try #require(successor)
        #expect(fixture.phases.isActive(next))
        #expect(fixture.foreign?.content == "neighbor draft")
    }

    @Test("Replacement during detached-row publication prevents the stale write")
    func publicationReplacementVetoesFinalization() throws {
        let fixture = Fixture(visible: "owner")
        var successor: TurnPhaseCenter.Turn?
        let observer = fixture.store.objectWillChange.sink { _ in
            if successor == nil {
                successor = fixture.phases.begin(sessionID: "owner", assistantID: "same")
            }
        }
        defer { observer.cancel() }

        #expect(!fixture.deliver())
        #expect(fixture.writes.isEmpty)
        #expect(fixture.own?.content == "writer draft")
        let next = try #require(successor)
        #expect(fixture.phases.isActive(next))
    }

    @Test("A mismatched presenter ID or a late completion after Stop may not write")
    func rejectsMismatchedAndStoppedAttempts() {
        let fixture = Fixture()
        #expect(!fixture.deliver(messageID: "wrong"))
        #expect(fixture.phases.isActive(fixture.turn))
        #expect(fixture.phases.move(to: .cancelled, for: fixture.turn))
        #expect(!fixture.deliver())
        #expect(fixture.writes.isEmpty)
        #expect(fixture.own?.content == "writer draft")
        #expect(fixture.foreign?.content == "neighbor draft")
    }
}
