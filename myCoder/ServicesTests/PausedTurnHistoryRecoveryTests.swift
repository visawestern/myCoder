import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Paused local history is not crashed history")
struct PausedTurnHistoryRecoveryTests {
    @Test(arguments: [false, true], [false, true])
    func durableTailKeepsOnlyItsOwnLivePausedRow(resetTail: Bool, hasLocalCopy: Bool) throws {
        try #require(TestRunDetector.isRunningTests)
        let failures = SendableBox<[String]>([])
        try AppLog.$failureSink.withValue({ line in failures.mutate { $0.append(line) } }) {
            try SyntheticFixtureDirectory.withDirectory { fixture in
                try verifyRecovery(resetTail: resetTail, hasLocalCopy: hasLocalCopy, fixture: fixture)
            }
        }
        #expect(failures.value.isEmpty)
    }

    private func verifyRecovery(resetTail: Bool, hasLocalCopy: Bool, fixture: SyntheticFixtureDirectory) throws {
        let project = fixture.root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let file = try fixture.fileURL(named: "history.sqlite")
        let db = DatabaseManager(preparingAt: file)
        defer { db.disconnectForReset() }
        let bridge = try ownedBridge(db, home: fixture.root)
        let session = "owned-session"
        try db.insertProject(id: project.path, name: "Fixture", path: project.path)
        bridge.createSession(id: session, projectId: project.path, title: "Fixture", directory: project.path)
        let exists = try db.hasSession(id: session)
        try #require(exists)
        let current = Message(
            id: "paused", role: .assistant, content: "Which result should I keep?",
            parts: [.text("Which result should I keep?")], isFinished: false
        )
        let orphan = Message(
            id: "old", role: .assistant, content: "Waiting for older-run to respond…",
            parts: [.text("Waiting for older-run to respond…")], isFinished: false
        )
        #expect(bridge.saveMessageReportingFailure(orphan, sessionId: session))
        #expect(bridge.saveMessageReportingFailure(current, sessionId: session))

        let phases = TurnPhaseCenter()
        let owner = phases.begin(sessionID: session, assistantID: current.id)
        #expect(phases.move(to: .requesting, for: owner))
        #expect(phases.move(to: .awaitingApproval(tool: "question"), for: owner))
        // Same assistant id as the stale row, but not its session's turn.
        let foreign = phases.begin(sessionID: "other-window-chat", assistantID: orphan.id)
        #expect(phases.move(to: .requesting, for: foreign))

        let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true), initialAppTheme: .paper)
        store.markdownPrewarmProjectRoot = project.path
        var localCopy = current
        localCopy.content = "Most recent in-memory question"
        if hasLocalCopy { store.feeds[session] = .init(messages: [localCopy]) }
        store.currentSessionID = session
        if resetTail { store.resetToTail(sessionId: session) }
        else { store.loadFromDatabase(sessionId: session) }

        // A second SQLite connection reads the actual settled data, not UI state.
        let readDB = DatabaseManager(preparingAt: file)
        defer { readDB.disconnectForReset() }
        let read = try ownedBridge(readDB, home: fixture.root)
        let diskLive = try #require(read.loadMessages(sessionId: session).first { $0.id == current.id })
        #expect(!diskLive.isFinished && !diskLive.wasInterrupted)
        #expect(diskLive.content == current.content)
        let visibleLive = try #require(store.messages.first { $0.id == current.id })
        #expect(!visibleLive.isFinished && !visibleLive.wasInterrupted)
        #expect(visibleLive.content == (hasLocalCopy ? localCopy.content : current.content))
        let diskOrphan = try #require(read.loadMessages(sessionId: session).first { $0.id == orphan.id })
        #expect(diskOrphan.isFinished && diskOrphan.wasInterrupted)
        #expect(diskOrphan.content == InterruptedTurnRepairLogic.interruptedNote)
        #expect(phases.isActive(owner))

        // After relaunch there is no live receipt: the formerly paused row
        // still receives ordinary interrupted recovery rather than being exempt forever.
        let reopened = MessageStore(bridge: read, initialRenderAppearance: (.black, true), initialAppTheme: .paper)
        reopened.markdownPrewarmProjectRoot = project.path
        reopened.loadFromDatabase(sessionId: session)
        let interrupted = try #require(bridge.loadMessages(sessionId: session).first { $0.id == current.id })
        #expect(interrupted.isFinished && interrupted.wasInterrupted)
        #expect(interrupted.content == current.content)
    }

    // History does not use credentials. An inert exact SQL backend keeps this
    // fixture from consulting Foundation preferences if a caller ever does.
    private func ownedBridge(_ db: DatabaseManager, home: URL) throws -> DatabaseBridge {
        let generation = try #require(db.startupReadReceipt)
        let credentials = ProviderAPIKeyStore(
            ownedBackend: SQLiteOwnedProviderCredentialBackend(database: db, expectedGeneration: generation))
        return DatabaseBridge(db: db, projectHomeDirectory: home, apiKeyStore: credentials)
    }
}
