import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@MainActor
@Suite("Opening chat history chooses a bounded reader")
struct SessionHistoryOpeningTests {
    @Test("Local or disconnected chats read exactly the SQLite tail and never ask the server",
          arguments: [true, false])
    func localTailWithNoRemoteRead(connected: Bool) async throws {
        let session = connected ? "5FE96A28-159E-4D9E-A091-06DB7F60C5B2" : "ses_disconnected"
        let bridge = DatabaseBridge(db: .createInMemory())
        bridge.createSession(id: session, projectId: ChatSession.standaloneProjectKey,
                             title: "Opening fixture", directory: ChatSession.standaloneProjectKey)
        try #require(bridge.sessionExistence(id: session) == true)
        for i in 0..<77 {
            let row = Message(id: "row-\(i)", role: .user, content: "message \(i)",
                              isFinished: true, timestamp: Date(timeIntervalSince1970: Double(i + 1)))
            try #require(bridge.saveMessageReportingFailure(row, sessionId: session))
        }

        let opening = SessionHistorySourceLogic.Opening(sessionID: session, serverConnected: connected)
        var reads = 0
        var rows: [Message] = []
        await opening.read(
            isCurrent: { true },
            local: { chat, limit in
                #expect(chat == session)
                #expect(limit == 60)
                reads += 1
                rows = bridge.loadMessageTail(sessionId: chat, take: limit)
            },
            server: { _, _ in Issue.record("Local history must not wait for the server reader") }
        )
        #expect(reads == 1)
        #expect(rows.map(\.id) == (17..<77).map { "row-\($0)" })
    }

    @Test("An online server chat requests exactly one bounded page for that chat")
    func onlineServerGetsBoundedRead() async {
        let opening = SessionHistorySourceLogic.Opening(sessionID: "ses_online", serverConnected: true)
        var received: [(String, Int)] = []
        await opening.read(
            isCurrent: { true },
            local: { _, _ in Issue.record("An online server chat must select its existing server reader") },
            server: { received.append(($0, $1)) }
        )
        #expect(received.count == 1)
        #expect(received.first?.0 == "ses_online")
        #expect(received.first?.1 == 60)
    }

    @Test("Opening canceled before the reader starts touches neither source", arguments: [true, false])
    func staleOpeningReadsNothing(connected: Bool) async {
        let opening = SessionHistorySourceLogic.Opening(sessionID: "ses_previous", serverConnected: connected)
        await opening.read(
            isCurrent: { false },
            local: { _, _ in Issue.record("Stale opening read from SQLite") },
            server: { _, _ in Issue.record("Stale opening went to the server reader") }
        )
    }
}
