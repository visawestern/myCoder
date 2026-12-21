import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("ACP terminal replies keep the captured chat and attempt")
struct ACPTerminalReplyOwnershipTests {
    private struct Write: Equatable {
        let sessionID: String
        let id: String
        let body: String
        let finished: Bool
        let streaming: Bool
    }

    @MainActor
    private final class Fixture {
        private final class Recording {
            var writes: [Write] = []
        }

        private let recording = Recording()
        let store: MessageStore
        let phases = TurnPhaseCenter()
        let a: TurnPhaseCenter.Turn
        let b: TurnPhaseCenter.Turn
        var writes: [Write] { recording.writes }

        init(visible: String = "b", detached: Bool = false) {
            let recording = self.recording
            let writer = StreamingMessageWriter(write: { row, session in
                recording.writes.append(Write(sessionID: session, id: row.id, body: row.content,
                                              finished: row.isFinished, streaming: row.isStreaming))
            }, schedule: { _, _ in Issue.record("A terminal reply must persist immediately") })
            store = MessageStore(streamingWriter: writer)
            a = phases.begin(sessionID: "a", assistantID: "same")
            b = phases.begin(sessionID: "b", assistantID: "same")
            phases.move(to: .requesting, for: a)
            phases.move(to: .requesting, for: b)
            store.currentSessionID = visible
            let row = Message(id: "same", role: .assistant, content: "own draft", isStreaming: true)
            store.feeds["a"] = detached ? .init(detachedStreaming: [row]) : .init(messages: [row])
            store.feeds["b"] = .init(messages: [
                Message(id: "same", role: .assistant, content: "other draft", isStreaming: true)
            ])
        }

        func finish(_ turn: TurnPhaseCenter.Turn) -> Bool {
            phases.move(to: .finished, for: turn)
        }
    }

    @Test(arguments: [false, true])
    func storeOwnerBeforeAnnouncingItsCompletion(detached: Bool) {
        let f = Fixture(detached: detached)
        var finishedAfterWrite = false
        #expect(f.phases.observeTerminal(for: f.a) { phase in
            finishedAfterWrite = phase == .finished && f.writes.count == 1
        })

        let delivered = f.store.deliverTerminalAssistantReply(for: f.a, phases: f.phases, finish: f.finish) {
            $0.content = "ACP answer"
        }

        #expect(finishedAfterWrite)
        #expect(delivered)
        #expect(f.writes == [Write(sessionID: "a", id: "same", body: "ACP answer", finished: true, streaming: false)])
        #expect(f.store.messages.first?.content == "other draft")
        #expect(f.store.messages.first?.isStreaming == true)
        #expect(f.phases.phase(for: "a") == .finished)
        #expect(f.phases.isActive(f.b))
    }

    @Test(arguments: [false, true])
    func sameIDSuccessorRetiresTheOldReply(beforePublication: Bool) {
        let f = Fixture(visible: "a", detached: true)
        var successor: TurnPhaseCenter.Turn?
        let renew = {
            guard successor == nil else { return }
            successor = f.phases.begin(sessionID: "a", assistantID: "same")
        }
        let observer = f.store.objectWillChange.sink { _ in renew() }
        defer { observer.cancel() }
        if beforePublication { renew() }

        let delivered = f.store.deliverTerminalAssistantReply(for: f.a, phases: f.phases, finish: {
            Issue.record("A retired turn must not finish another attempt")
            return f.finish($0)
        }) { _ in
            Issue.record("A retired reply must not write")
        }

        #expect(!delivered)
        #expect(f.writes.isEmpty)
        #expect(f.store.feeds["a"]?.detachedStreaming.first?.content == "own draft")
        #expect(successor.map { f.phases.isActive($0) } == true)
        #expect(f.phases.isActive(f.b))
    }

    @Test(arguments: ["missing", "wrong role", "ambiguous"])
    func absentOrInvalidOwnerDoesNotReportDelivery(kind: String) {
        let f = Fixture()
        switch kind {
        case "missing":
            f.store.feeds.removeValue(forKey: "a")
        case "wrong role":
            f.store.feeds["a"] = .init(messages: [Message(id: "same", role: .user, content: "not an assistant")])
        default:
            let duplicate = Message(id: "same", role: .assistant, content: "duplicate")
            f.store.feeds["a"] = .init(messages: [duplicate], detachedStreaming: [duplicate])
        }

        #expect(!f.store.deliverTerminalAssistantReply(for: f.a, phases: f.phases, finish: f.finish) { _ in
            Issue.record("An invalid row must not receive an ACP reply")
        })
        #expect(f.writes.isEmpty)
        #expect(f.store.messages.first?.content == "other draft")
        #expect(f.phases.phase(for: "a") == .finished)
        #expect(f.phases.isActive(f.b))
    }

    @Test func standaloneReplyUpdatesOnlyTheUnsavedFeed() {
        let f = Fixture()
        let standalone = f.phases.begin(sessionID: nil, assistantID: "same")
        f.phases.move(to: .requesting, for: standalone)
        f.store.feeds[""] = .init(messages: [
            Message(id: "same", role: .assistant, content: "standalone draft", isStreaming: true)
        ])

        #expect(f.store.deliverTerminalAssistantReply(for: standalone, phases: f.phases, finish: f.finish) {
            $0.content = "standalone answer"
        })

        #expect(f.writes.isEmpty)
        #expect(f.store.feeds[""]?.messages.first?.content == "standalone answer")
        #expect(f.store.feeds[""]?.messages.first?.isFinished == true)
        #expect(f.store.messages.first?.content == "other draft")
        #expect(f.phases.phase(for: nil) == .finished)
        #expect(f.phases.isActive(f.a))
        #expect(f.phases.isActive(f.b))
    }

    @Test func terminalObserverSeesOwnReplyBeforeStartingSameIDSuccessor() {
        let f = Fixture()
        var successor: TurnPhaseCenter.Turn?
        let observerInstalled = f.phases.observeTerminal(for: f.a) { _ in
            #expect(f.writes.map(\.body) == ["own answer"])
            successor = f.phases.begin(sessionID: "a", assistantID: "same")
        }
        #expect(observerInstalled)

        #expect(!f.store.deliverTerminalAssistantReply(for: f.a, phases: f.phases, finish: f.finish) {
            $0.content = "own answer"
        }, "The reply was written, but the successor has already superseded its receipt")

        #expect(successor.map { f.phases.isActive($0) } == true)
        #expect(f.writes.map(\.sessionID) == ["a"])
        #expect(f.store.messages.first?.content == "other draft")
    }
}
