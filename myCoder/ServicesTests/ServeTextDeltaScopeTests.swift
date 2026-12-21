import Combine
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Serve text deltas keep the exact active turn and chat")
struct ServeTextDeltaScopeTests {
    private struct Write: Equatable {
        let sessionID: String
        let text: String
    }

    @Test(arguments: [false, true])
    func deltaUsesOwningRowEvenWhenBothChatsStreamSameID(detached: Bool) {
        var writes: [Write] = []
        let writer = StreamingMessageWriter(write: { row, sid in writes.append(Write(sessionID: sid, text: row.content)) })
        let store = MessageStore(streamingWriter: writer)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "a", assistantID: "same")
        let other = phases.begin(sessionID: "b", assistantID: "same")
        store.currentSessionID = "b"
        var draft = row("")
        draft.setServeThinkingPlaceholder(SendStatusText.thinkingPlaceholder(modelID: "fixture"))
        store.feeds["a"] = detached ? .init(detachedStreaming: [draft]) : .init(messages: [draft])
        store.feeds["b"] = .init(messages: [row("other stream")])

        #expect(store.appendServeTextDelta("safe content", for: turn, phases: phases) != nil)

        let ownRow = detached ? store.feeds["a"]?.detachedStreaming.first : store.feeds["a"]?.messages.first
        #expect(ownRow?.content == "safe content")
        #expect(store.messages.first?.content == "other stream")
        #expect(phases.isActive(other))
        #expect(writes == [Write(sessionID: "a", text: "safe content")])
    }

    @Test(arguments: ["late", "replacement role", "missing", "retired during publication", "empty"])
    func rejectedDeltaDoesNotWriteOrRetarget(caseName: String) {
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Rejected delta must not write") })
        let store = MessageStore(streamingWriter: writer)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: "a", assistantID: "same")
        store.currentSessionID = "a"
        store.feeds["b"] = .init(messages: [row("other stream")])
        if caseName != "missing" {
            store.feeds["a"] = .init(messages: [
                row("owning stream", role: caseName == "replacement role" ? .user : .assistant)
            ])
        }
        if caseName == "late" { _ = phases.begin(sessionID: "a", assistantID: "same") }

        var retired = false
        let observer = store.objectWillChange.sink { _ in
            guard caseName == "retired during publication", !retired else { return }
            retired = true
            _ = phases.begin(sessionID: "a", assistantID: "same")
        }
        defer { observer.cancel() }

        let text = caseName == "empty" ? "" : "must not be applied"
        #expect(store.appendServeTextDelta(text, for: turn, phases: phases) == nil)
        #expect(store.feeds["a"]?.messages.first?.content == (caseName == "missing" ? nil : "owning stream"))
        #expect(store.feeds["b"]?.messages.first?.content == "other stream")
        #expect(retired == (caseName == "retired during publication"))
    }

    private func row(_ text: String, role: MessageRole = .assistant) -> Message {
        Message(id: "same", role: role, content: text, isStreaming: true)
    }
}
