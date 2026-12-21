import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@Suite("Window chat notes and context remain tied to the owning database")
struct WindowChatHistoryTests {
    private let session = "identical-chat"
    private let row = "identical-message"

    private func database(content: String) throws -> DatabaseBridge {
        let bridge = DatabaseBridge(db: .createInMemory())
        bridge.createSession(id: session, projectId: ChatSession.standaloneProjectKey,
                             title: "Synthetic window", directory: ChatSession.standaloneProjectKey)
        try #require(bridge.sessionExistence(id: session) == true)
        let message = Message(id: row, role: .user, content: content, isFinished: true)
        try #require(bridge.saveMessageReportingFailure(message, sessionId: session))
        return bridge
    }

    @Test func aTaskNoteNeverWritesIntoTheOtherWindowsIdenticallyNamedChat() throws {
        let first = try database(content: "history A")
        let second = try database(content: "history B")
        let a = WindowChatHistory(database: first)
        let b = WindowChatHistory(database: second)
        let note = Message(role: .assistant, content: "note A", agentName: "orchestrator", isFinished: true)

        a.saveNote(note, sessionID: session)
        #expect(Set(a.messages(sessionID: session).map(\.content)) == ["history A", "note A"])
        #expect(b.messages(sessionID: session).map(\.content) == ["history B"])
        #expect(b.messages(sessionID: "missing-chat").isEmpty)
    }

    @Test func detachedHistoryKeepsItsCapturedWindowOwnerAndLimit() async throws {
        let a = WindowChatHistory(database: try database(content: "history A"))
        let b = WindowChatHistory(database: try database(content: "history B"))
        let sessionID = session
        let aTail = Task.detached { a.tail(sessionID: sessionID, take: 1).map(\.content) }
        let bTail = Task.detached { b.tail(sessionID: sessionID, take: 1).map(\.content) }
        #expect(await aTail.value == ["history A"])
        #expect(await bTail.value == ["history B"])
        #expect(a.tail(sessionID: sessionID, take: 0).isEmpty)
    }
}
