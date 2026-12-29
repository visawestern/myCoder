import Testing
import Foundation
import SwiftUI
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// The message store holds one feed per chat so a model turn can keep writing
/// while the user reads another conversation.
@MainActor
@Suite("MessageStore background streaming")
struct MessageStoreBackgroundStreamingTests {

    /// - Input: no profile or external project; fixed synthetic session IDs.
    /// - Output: the actual MessageStore with a private in-memory SQLite bridge.
    /// - What: routes every store read/write to this fixture and bypasses process theme defaults.
    /// - Dependencies: DatabaseManager, DatabaseBridge, explicit synthetic appearance.
    private func makeStore() throws -> MessageStore {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let root = "/synthetic-r11-background-" + UUID().uuidString
        try database.insertProject(id: root, name: "R11 synthetic", path: root)
        for id in ["ses_visible", "ses_background", "ses_a", "ses_b", "ses_live", "ses_owner", "ses_empty"] {
            try database.insertSession(id: id, projectId: root, title: id, directory: root)
        }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: root))
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        try #require(store.dbBridge === bridge)
        return store
    }

    @Test("A background append lands in its own chat and not in the visible one")
    func appendToBackgroundSession() throws {
        let store = try makeStore()
        store.currentSessionID = "ses_visible"
        store.append(Message(role: .user, content: "visible turn"))

        store.append(
            Message(id: "bg-assistant", role: .assistant, content: "streaming…", isStreaming: true),
            to: "ses_background"
        )

        #expect(store.messages.map(\.content) == ["visible turn"])
        #expect(store.messages(in: "ses_background").map(\.id) == ["bg-assistant"])
    }

    @Test("Switching chats shows the other feed without dropping the first")
    func switchingChatsKeepsEveryFeed() throws {
        let store = try makeStore()
        store.currentSessionID = "ses_a"
        store.append(Message(id: "a1", role: .user, content: "A"))
        store.currentSessionID = "ses_b"
        store.append(Message(id: "b1", role: .user, content: "B"))

        #expect(store.messages.map(\.id) == ["b1"])
        store.currentSessionID = "ses_a"
        #expect(store.messages.map(\.id) == ["a1"])
        #expect(store.messages(in: "ses_b").map(\.id) == ["b1"])
        #expect(store.dbBridge.loadMessageTail(sessionId: "ses_a", take: nil).map(\.id) == ["a1"])
        #expect(store.dbBridge.loadMessageTail(sessionId: "ses_b", take: nil).map(\.id) == ["b1"])
    }

    @Test("A streaming message marks its session as active until it finishes")
    func streamingSessionIDsFollowTheTurn() throws {
        let store = try makeStore()
        let streaming = Message(id: "live", role: .assistant, content: "", isStreaming: true)
        store.append(streaming, to: "ses_live")

        #expect(store.streamingSessionIDs == ["ses_live"])

        store.setFinished(id: "live")

        #expect(store.streamingSessionIDs.isEmpty)
        #expect(store.message(id: "live")?.isFinished == true)
    }

    @Test("A chunk updates the message in a chat the user is not looking at")
    func updateByIDWorksAcrossFeeds() throws {
        let store = try makeStore()
        store.currentSessionID = "ses_visible"
        store.append(Message(role: .user, content: "reading this"))
        store.append(
            Message(id: "bg", role: .assistant, content: "", isStreaming: true),
            to: "ses_background"
        )

        store.update(id: "bg") { message in
            message.content = "background chunk"
        }

        #expect(store.messages.map(\.content) == ["reading this"])
        #expect(store.messages(in: "ses_background").first?.content == "background chunk")
    }

    @Test("A message resolves to the session that owns it")
    func owningSessionResolution() throws {
        let store = try makeStore()
        store.append(Message(id: "owned", role: .user, content: "hi"), to: "ses_owner")

        #expect(store.sessionID(owningMessageID: "owned") == "ses_owner")
        #expect(store.sessionID(owningMessageID: "missing") == nil)
    }

    @Test("Detaching keeps background feeds and their streaming state")
    func detachPreservesBackgroundTurns() throws {
        let store = try makeStore()
        store.currentSessionID = "ses_background"
        store.append(
            Message(id: "bg", role: .assistant, content: "", isStreaming: true)
        )

        store.detach()

        #expect(store.currentSessionID == nil)
        #expect(store.messages.isEmpty)
        #expect(store.messages(in: "ses_background").map(\.id) == ["bg"])
        #expect(store.streamingSessionIDs == ["ses_background"])
        #expect(store.hasLoadedMessages(sessionID: "ses_background"))
    }

    @Test("A chat is only considered cached when it has a loaded feed")
    func loadedMessagesDecision() throws {
        let store = try makeStore()
        #expect(store.hasLoadedMessages(sessionID: "ses_empty") == false)

        store.append(Message(role: .user, content: "hello"), to: "ses_empty")

        #expect(store.hasLoadedMessages(sessionID: "ses_empty"))
    }
}
