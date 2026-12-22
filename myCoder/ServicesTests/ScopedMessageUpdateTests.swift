import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("A scoped message update keeps its captured chat")
struct ScopedMessageUpdateTests {
    private struct Write: Equatable {
        let sessionID: String
        let content: String
        let interrupted: Bool
    }

    @MainActor
    private final class Fixture {
        let store: MessageStore
        private let recording: Recording

        private final class Recording {
            var writes: [Write] = []
        }

        var writes: [Write] { recording.writes }

        init(visible: String) {
            let recording = Recording()
            self.recording = recording
            let writer = StreamingMessageWriter(write: { message, session in
                recording.writes.append(Write(sessionID: session, content: message.content,
                                              interrupted: message.wasInterrupted))
            }, schedule: { _, _ in
                Issue.record("Terminal snapshot must not be deferred")
            })
            store = MessageStore(streamingWriter: writer)
            store.currentSessionID = visible
        }
    }

    @Test(arguments: [false, true])
    func onlyOwningRowStopsWhenVisibleChatHasSameID(detached: Bool) throws {
        let fixture = Fixture(visible: "b")
        let store = fixture.store
        store.feeds["a"] = feed([row("owning draft", time: 3)], detached: detached)
        store.feeds["b"] = feed([row("visible draft", time: 4)])

        store.update(id: "same", in: "a") { message in
            message.finishInterrupted()
            message.content = "stopped draft"
        }

        let owning = try #require(detached ? store.feeds["a"]?.detachedStreaming.first :
            store.feeds["a"]?.messages.first)
        #expect(owning.isStreaming == false)
        #expect(owning.wasInterrupted == true)
        #expect(owning.content == "stopped draft")
        #expect(store.messages.first?.content == "visible draft")
        #expect(store.messages.first?.isStreaming == true)
        #expect(fixture.writes == [Write(sessionID: "a", content: "stopped draft", interrupted: true)])
    }

    @Test(arguments: [false, true])
    func missingOrAmbiguousExactScopeNeverFallsBack(ambiguous: Bool) {
        let fixture = Fixture(visible: "b")
        let store = fixture.store
        store.feeds["b"] = feed([row("visible draft", time: 4)])
        if ambiguous {
            var owningFeed = feed([row("rendered duplicate", time: 2)])
            owningFeed.detachedStreaming = [row("detached duplicate", time: 3)]
            store.feeds["a"] = owningFeed
        }

        store.update(id: "same", in: "a") { _ in
            Issue.record("A missing or ambiguous owner must not run the mutation")
        }

        #expect(store.messages.first?.content == "visible draft")
        #expect(fixture.writes.isEmpty)
    }

    @Test func unsavedScopeUpdatesWithoutWritingOrTouchingSameIDInVisibleChat() {
        let fixture = Fixture(visible: "b")
        let store = fixture.store
        store.feeds[""] = feed([row("unsaved draft", time: 3)])
        store.feeds["b"] = feed([row("visible draft", time: 4)])

        store.update(id: "same", in: nil) { $0.finishInterrupted() }

        #expect(store.feeds[""]?.messages.first?.wasInterrupted == true)
        #expect(store.messages.first?.wasInterrupted == false)
        #expect(fixture.writes.isEmpty)
    }

    @Test(arguments: [false, true])
    func synchronousSelectionChangeDoesNotRetargetUpdate(replace: Bool) {
        let fixture = Fixture(visible: "a")
        let store = fixture.store
        let owning = row("owning draft", time: 3, streaming: false)
        store.feeds["a"] = feed([owning])
        store.feeds["b"] = feed([row("visible draft", time: 4)])
        var moved = false
        let observer = store.objectWillChange.sink { [weak store] _ in
            guard let store, !moved else { return }
            moved = true
            let detached = replace ? row("replacement", time: 5) : owning
            store.feeds["a"] = feed([detached], detached: true)
            store.currentSessionID = "b"
        }
        defer { observer.cancel() }

        store.update(id: "same", in: "a") { $0.finishInterrupted() }

        #expect(moved)
        #expect(store.currentSessionID == "b")
        #expect(store.messages.first?.wasInterrupted == false)
        #expect(store.feeds["a"]?.detachedStreaming.first?.wasInterrupted == !replace)
        #expect(fixture.writes == (replace ? [] : [Write(sessionID: "a", content: "owning draft", interrupted: true)]))
    }

    private func row(_ content: String, time: TimeInterval, streaming: Bool = true) -> Message {
        Message(id: "same", role: .assistant, content: content, isStreaming: streaming,
                timestamp: Date(timeIntervalSince1970: time))
    }

    private func feed(_ rows: [Message], detached: Bool = false) -> MessageStore.SessionFeed {
        var feed = MessageStore.SessionFeed()
        if detached { feed.detachedStreaming = rows }
        else { feed.messages = rows }
        return feed
    }
}
