import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Paused local history is not crashed history")
struct PausedTurnHistoryRecoveryTests {
    @Test(arguments: [false, true], [false, true])
    func durableTailKeepsOnlyItsOwnLivePausedRow(resetTail: Bool, hasLocalCopy: Bool) throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("paused-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            AppLog.attempt("Remove paused history fixture") { try FileManager.default.removeItem(at: home) }
        }
        let file = home.appendingPathComponent("history.sqlite")
        let bridge = DatabaseBridge(db: DatabaseManager(preparingAt: file))
        let session = "owned-session"
        bridge.createSession(id: session, projectId: "/fixture", title: "Fixture", directory: "/fixture")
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

        let store = MessageStore(bridge: bridge, historyTurnPhases: phases)
        var localCopy = current
        localCopy.content = "Most recent in-memory question"
        if hasLocalCopy { store.feeds[session] = .init(messages: [localCopy]) }
        store.currentSessionID = session
        if resetTail { store.resetToTail(sessionId: session) }
        else { store.loadFromDatabase(sessionId: session) }

        // A second SQLite connection reads the actual settled data, not UI state.
        let read = DatabaseBridge(db: DatabaseManager(preparingAt: file))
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
        let reopened = MessageStore(bridge: read)
        reopened.loadFromDatabase(sessionId: session)
        let interrupted = try #require(bridge.loadMessages(sessionId: session).first { $0.id == current.id })
        #expect(interrupted.isFinished && interrupted.wasInterrupted)
        #expect(interrupted.content == current.content)
    }
}
