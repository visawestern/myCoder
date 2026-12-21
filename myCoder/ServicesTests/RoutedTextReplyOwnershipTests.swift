import Combine
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Text-only routes settle only the originating turn")
struct RoutedTextReplyOwnershipTests {
    @MainActor
    private final class Fixture {
        private final class Writes { var values: [(String, Message)] = [] }
        private let recorded = Writes()
        let phases = TurnPhaseCenter()
        let store: MessageStore
        let turn: TurnPhaseCenter.Turn

        var writes: [(String, Message)] { recorded.values }
        var own: Message? { store.feeds["owner"]?.detachedStreaming.first }
        var foreign: Message? { store.feeds["neighbor"]?.messages.first }

        init(visible: String = "neighbor") {
            let recorded = self.recorded
            store = MessageStore(streamingWriter: .init(
                write: { recorded.values.append(($1, $0)) },
                schedule: { _, _ in Issue.record("The terminal write must not be throttled") }))
            store.currentSessionID = visible
            var own = Message(id: "same", role: .assistant, content: "draft", isStreaming: true)
            own.parts = [.text("part"), .routeInfo(chips: ["outdated"])]
            store.feeds["owner"] = .init(detachedStreaming: [own])
            store.feeds["neighbor"] = .init(messages: [
                Message(id: "same", role: .assistant, content: "neighbor draft", isStreaming: true),
            ])
            turn = phases.begin(sessionID: "owner", assistantID: "same")
            phases.move(to: .requesting, for: turn)
        }

        func deliver(_ outcome: RoutedTurnOutcome, streamedText: String = "") -> Bool {
            store.deliverRoutedTextReply(outcome, for: turn, phases: phases, streamedText: streamedText,
                stoppedPlaceholder: "Stopped", finish: { phases.move(to: $1, for: $0) })
        }
    }

    @Test("Statuses, writer inputs and route evidence reach the captured detached row",
          arguments: [RoutedTurnStatus.completed, .reviewLimitReached, .cancelled, .failed(message: "node failed")])
    func scopedTerminal(status: RoutedTurnStatus) throws {
        let fixture = Fixture()
        let expectedPhase: TurnPhase
        let expectedBody: String
        switch status {
        case .completed:
            expectedPhase = .finished
            expectedBody = "last draft"
        case .reviewLimitReached:
            expectedPhase = .finished
            expectedBody = "last draft\n⏳ Running tools..."
        case .cancelled:
            expectedPhase = .cancelled
            expectedBody = "own recovered text from its longer stream"
        case .failed(let message):
            expectedPhase = .failed(reason: message)
            expectedBody = message
        }
        let usage = UsageCapture(promptTokens: 2, completionTokens: 3, modelID: "bounded", providerID: "fixture")
        let route = RoutedTurnOutcome(
            status: status, finalText: "last draft\n⏳ Running tools...", entries: [], usage: usage,
            chips: ["Planning → fixture/bounded"], rawResponses: ["fixture node response"])
        var publication: (phase: TurnPhase, body: String?)?
        let installed = fixture.phases.observeTerminal(for: fixture.turn) { phase in
            publication = (phase, fixture.writes.first?.1.content)
        }
        #expect(installed)
        #expect(fixture.deliver(route, streamedText: "own recovered text from its longer stream"))
        #expect(publication?.phase == expectedPhase)
        #expect(publication?.body == expectedBody)
        #expect(fixture.writes.map(\.0) == ["owner"])
        let own = try #require(fixture.own)
        #expect(own.content == expectedBody)
        #expect(own.isFinished && !own.isStreaming)
        #expect(own.wasInterrupted == (status == .cancelled))
        #expect(own.usage == usage)
        #expect(own.rawResponses == ["fixture node response"])
        #expect(own.parts.count == 2)
        let chips = own.parts.flatMap { part -> [String] in
            if case .routeInfo(let values) = part { return values }
            return []
        }
        #expect(chips == route.chips)
        #expect(fixture.foreign?.content == "neighbor draft")
        #expect(fixture.foreign?.isStreaming == true)
    }

    @Test("Retry from a terminal observer sees the original outcome and then owns the row")
    func retryOwnsRowAfterTerminal() throws {
        let fixture = Fixture()
        var successor: TurnPhaseCenter.Turn?
        let installed = fixture.phases.observeTerminal(for: fixture.turn) { _ in
            let next = fixture.phases.begin(sessionID: "owner", assistantID: "same")
            successor = next
            let updated = fixture.store.updateLiveAssistantReply(for: next, phases: fixture.phases) {
                $0.beginRetry(isStreaming: false)
                $0.content = "retry content"
            }
            #expect(updated)
        }
        #expect(installed)
        #expect(!fixture.deliver(.init(status: .completed, finalText: "first result", entries: [], chips: [])))
        #expect(fixture.writes.map { $0.1.content } == ["first result", "retry content"])
        #expect(fixture.own?.content == "retry content")
        let captured = try #require(successor)
        #expect(fixture.phases.isActive(captured))
    }

    @Test("A replaced attempt does not replay its cancellation payload")
    func replacedBeforeRowPublication() throws {
        let fixture = Fixture(visible: "owner")
        var successor: TurnPhaseCenter.Turn?
        let observer = fixture.store.objectWillChange.sink { _ in
            if successor == nil { successor = fixture.phases.begin(sessionID: "owner", assistantID: "same") }
        }
        defer { observer.cancel() }
        #expect(!fixture.deliver(.init(status: .cancelled, finalText: "stale route", entries: [], chips: [])))
        #expect(fixture.writes.isEmpty)
        #expect(fixture.own?.content == "draft")
        let captured = try #require(successor)
        #expect(fixture.phases.isActive(captured))
    }
}
