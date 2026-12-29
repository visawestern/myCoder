import Combine
import Foundation
import SwiftUI
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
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
            var lastMessage: Message?
        }

        private let recorded = RecordedWrites()
        let phases = TurnPhaseCenter()
        let store: MessageStore
        let owner: TurnPhaseCenter.Turn
        let other: TurnPhaseCenter.Turn

        var writes: [Write] { recorded.values }
        var lastMessage: Message? { recorded.lastMessage }

        init(visible: String = "other", detached: Bool = false) {
            let recorded = self.recorded
            let database = DatabaseManager.createInMemory()
            #expect(database.isInMemory && database.dbPath == ":memory:")
            let bridge = DatabaseBridge(db: database,
                projectHomeDirectory: URL(fileURLWithPath: "/synthetic-oag06-terminal-" + UUID().uuidString))
            store = MessageStore(streamingWriter: StreamingMessageWriter(
                write: { row, chat in
                    recorded.values.append(Write(chat: chat, body: row.content, finished: row.isFinished,
                                                 interrupted: row.wasInterrupted))
                    recorded.lastMessage = row
                },
                schedule: { _, _ in Issue.record("Terminal rows should not need delayed persistence") }
            ), bridge: bridge, initialRenderAppearance: (.black, true))
            #expect(store.dbBridge === bridge)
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

    @Test("Partial transport failure persists owner text, reasoning and completed tools before failed observers",
          arguments: [false, true])
    func interruptedTransportKeepsExactOwnerReply(detached: Bool) throws {
        let fixture = Fixture(detached: detached)
        let terminal = TurnPhase.failed(reason: "transport fixture stopped")
        let start = Date(timeIntervalSince1970: 10)
        let end = Date(timeIntervalSince1970: 20)
        let timeline: [MessagePartContent] = [
            .text("prior prose"), .toolCall(name: "read_file", args: "{}", result: "verified", callID: "prior-id"),
        ]
        var observed = false
        #expect(fixture.phases.observeTerminal(for: fixture.owner) { phase in
            observed = phase == terminal && fixture.writes.map(\.body) == ["actual partial"]
                && fixture.lastMessage?.wasInterrupted == true
        })
        #expect(fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases, finish: { fixture.phases.move(to: terminal, for: $0) }
        ) { message in
            MessageResponseMergeLogic.finalizeInterruptedTransportReply(
                &message, finalText: "actual partial", reasoning: "exact reasoning ", timeline: timeline,
                usage: nil, rawEvents: ["prior receipt"], failureNotice: "transport fixture stopped",
                reasoningStartedAt: start, finishedAt: end)
        })
        #expect(observed)
        let row = try #require(fixture.lastMessage)
        #expect(row.id == "same")
        #expect(row.content == "actual partial")
        #expect(row.reasoning == "exact reasoning ")
        #expect(row.rawResponses == ["prior receipt"])
        #expect(row.reasoningStartedAt == start)
        #expect(row.reasoningEndedAt == end)
        #expect(row.isFinished && row.wasInterrupted && !row.isStreaming)
        let texts = row.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }
        #expect(texts == ["prior prose", "actual partial"])
        #expect(row.parts.contains(where: {
            if case .toolCall(let name, let args, let result, let id) = $0 {
                return name == "read_file" && args == "{}" && result == "verified" && id == "prior-id"
            }
            return false
        }))
        #expect(row.parts.contains(where: {
            if case .reasoning("exact reasoning ") = $0 { return true }
            return false
        }))
        #expect(row.parts.contains(where: {
            if case .orchestratorNote("⚠︎ transport fixture stopped") = $0 { return true }
            return false
        }))
        #expect(fixture.writes.map(\.chat) == ["owner"])
        #expect(fixture.foreignContent == "foreign draft")
        #expect(fixture.phases.phase(for: "owner") == terminal)
        #expect(fixture.phases.isActive(fixture.other))
        #expect(MessageEditLogic.canResend(row))
    }

    @Test("Failing partial attempt cannot overwrite a successor installed during its terminal publication")
    func partialFailureNeverWritesAfterSameIDRetryStarts() throws {
        let fixture = Fixture()
        let terminal = TurnPhase.failed(reason: "fixture interruption")
        var successor: TurnPhaseCenter.Turn?
        let observed = fixture.phases.observeTerminal(for: fixture.owner) { phase in
            #expect(phase == terminal)
            #expect(fixture.lastMessage?.wasInterrupted == true)
            #expect(fixture.writes.map(\.body) == ["actual partial"])
            let next = fixture.phases.begin(sessionID: "owner", assistantID: "same")
            successor = next
            #expect(fixture.store.updateLiveAssistantReply(for: next, phases: fixture.phases) {
                $0.beginRetry(isStreaming: false)
                $0.content = "new attempt"
            })
        }
        #expect(observed)
        #expect(!fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases, finish: { fixture.phases.move(to: terminal, for: $0) }
        ) { message in
            MessageResponseMergeLogic.finalizeInterruptedTransportReply(
                &message, finalText: "actual partial", reasoning: "", timeline: [], usage: nil, rawEvents: [],
                failureNotice: "fixture interruption", reasoningStartedAt: nil, finishedAt: Date(timeIntervalSince1970: 20))
        })
        let next = try #require(successor)
        #expect(fixture.phases.isActive(next))
        #expect(!fixture.store.deliverTerminalAssistantReply(
            for: fixture.owner, phases: fixture.phases,
            finish: { _ in
                Issue.record("The old failure must not settle a successor")
                return false
            }
        ) { _ in Issue.record("The old failure must not write again") })
        #expect(fixture.writes == [
            Write(chat: "owner", body: "actual partial", finished: true, interrupted: true),
            Write(chat: "owner", body: "new attempt", finished: false, interrupted: false),
        ])
        #expect(fixture.foreignContent == "foreign draft")
    }

    @Test("Reasoning-only interrupted reply keeps its host notice and Retry without synthetic model text")
    func reasoningOnlyFailureRemainsDistinct() throws {
        var row = Message(id: "interrupted", role: .assistant, content: "pending placeholder",
                          isStreaming: true, parts: [.compiledContext("owned context"), .routeInfo(chips: ["route"])])
        MessageResponseMergeLogic.finalizeInterruptedTransportReply(
            &row, finalText: "", reasoning: "observed reasoning", timeline: [], usage: nil, rawEvents: [],
            failureNotice: "transport fixture stopped", reasoningStartedAt: nil, finishedAt: Date(timeIntervalSince1970: 20))
        #expect(row.content.isEmpty)
        #expect(row.reasoning == "observed reasoning")
        #expect(row.isFinished && row.wasInterrupted && !row.isStreaming)
        #expect(!row.parts.contains(where: {
            if case .text = $0 { return true }
            return false
        }))
        #expect(row.parts.contains(where: {
            if case .compiledContext("owned context") = $0 { return true }
            return false
        }))
        #expect(row.parts.contains(where: {
            if case .routeInfo(let chips) = $0 { return chips == ["route"] }
            return false
        }))
        #expect(MessageEditLogic.canResend(row))
        #expect(MessageEditLogic.shouldShowActions(hasToolCalls: false, isStreaming: row.isStreaming,
            canEdit: MessageEditLogic.canEdit(row), displayText: "", isInterruptedAssistant: true))
        #expect(!MessageEditLogic.shouldShowActions(hasToolCalls: false, isStreaming: true,
            canEdit: false, displayText: "", isInterruptedAssistant: true))
        #expect(!MessageEditLogic.shouldShowActions(hasToolCalls: false, isStreaming: false,
            canEdit: true, displayText: ""))
        let earlier = Message(id: "earlier", role: .assistant, content: "earlier", reasoning: "earlier thought",
                              isFinished: true)
        let successor = Message(id: "successor", role: .assistant, content: "later", reasoning: "later thought",
                                isFinished: true)
        let displayed = MessageDisplayLogic.messagesForDisplay([
            Message(id: "user", role: .user, content: "request"), earlier, row, successor,
        ])
        #expect(displayed.map(\.id) == ["user", "earlier", "interrupted", "successor"])
        let failure = try #require(displayed.first(where: { $0.id == "interrupted" }))
        #expect(failure.reasoning == "observed reasoning")
        #expect(failure.parts.contains(where: {
            if case .orchestratorNote("⚠︎ transport fixture stopped") = $0 { return true }
            return false
        }))
        #expect(displayed.last?.reasoning == "later thought")
        var noticeOnly = Message(id: "notice", role: .assistant, content: "", isStreaming: true)
        MessageResponseMergeLogic.finalizeInterruptedTransportReply(
            &noticeOnly, finalText: "", reasoning: "", timeline: [], usage: nil, rawEvents: [],
            failureNotice: "transport fixture stopped", reasoningStartedAt: nil, finishedAt: Date(timeIntervalSince1970: 20))
        #expect(MessageDisplayLogic.shouldDisplay(noticeOnly))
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
