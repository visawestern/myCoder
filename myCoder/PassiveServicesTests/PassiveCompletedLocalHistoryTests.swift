import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage

@Suite("Per-feed local history completion")
struct PassiveCompletedLocalHistoryTests {
    @Test("Actual A/B/A local reads admit only the current visit; dropping one retained feed requires a fresh read")
    @MainActor
    func retainedFeedReceipt() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let home = try OwnedPassiveFixtureDirectory.absentChild("passive-local-history-" + UUID().uuidString)
        let root = home.appendingPathComponent("project").path
        let a = "synthetic-A", b = "synthetic-B", empty = "synthetic-empty"
        try db.insertProject(id: root, name: "Fixture", path: root)
        for session in [a, b, empty] {
            try db.insertSession(id: session, projectId: root, title: session, directory: root)
            if session == empty { continue }
            for index in 0..<4 {
                try db.insertMessage(id: "\(session)-u\(index)", sessionId: session, role: "user", content: "question")
                try db.insertMessage(id: "\(session)-a\(index)", sessionId: session, role: "assistant", content: "answer")
            }
        }
        let rawA = try db.getMessageTail(sessionId: a, take: 60).map(\.id)
        let rawB = try db.getMessageTail(sessionId: b, take: 60).map(\.id)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic history writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
                                 initialRenderAppearance: (.black, true), initialAppTheme: .paper)
        try sql.execute("PRAGMA query_only = ON")
        let before = sql.totalChanges

        store.loadFromDatabase(sessionId: a, limit: 60)
        let firstA = store.partsHydrationVisitID
        #expect(store.messages.map(\.id) == rawA)
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: firstA))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: b, visitID: firstA))
        #expect(store.loadedSessionID == nil) // never sets the active marker

        store.currentSessionID = b
        let firstB = store.partsHydrationVisitID
        #expect(firstB != firstA)
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: firstB))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: b, visitID: firstB))
        store.loadFromDatabase(sessionId: b, limit: 60)
        #expect(store.messages.map(\.id) == rawB)
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: b, visitID: firstB))
        store.loadedSessionID = b // simulate the unchanged ordinary completion observer's marker

        store.currentSessionID = a
        let returnedA = store.partsHydrationVisitID
        #expect(returnedA != firstA && returnedA != firstB)
        #expect(store.messages.map(\.id) == rawA)
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: returnedA))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: firstA))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: b, visitID: returnedA))
        #expect(store.loadedSessionID == b)

        // The existing cross-window reconciliation drops only an inactive
        // cached feed, so a new visit cannot revive the old completion.
        store.currentSessionID = b
        store.reconcileWorkspaceTurn(sessionID: a)
        #expect(!store.hasLoadedMessages(sessionID: a))
        store.currentSessionID = a
        let reopenedA = store.partsHydrationVisitID
        #expect(store.messages.isEmpty)
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: reopenedA))
        store.loadFromDatabase(sessionId: a, limit: 60)
        #expect(store.messages.map(\.id) == rawA)
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: reopenedA))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: returnedA))
        #expect(store.loadedSessionID == b)

        store.loadFromDatabase(sessionId: empty, limit: 60)
        #expect(store.messages.isEmpty)
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: empty, visitID: store.partsHydrationVisitID))
        store.currentSessionID = a
        let latestA = store.partsHydrationVisitID
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: latestA))
        #expect(sql.totalChanges == before)
        #expect(try db.getMessageTail(sessionId: a, take: 60).map(\.id) == rawA)
        #expect(try db.getMessageTail(sessionId: b, take: 60).map(\.id) == rawB)

        // Replacing even the same synthetic connection clears its prepared
        // generation, and therefore cannot grant a retained receipt authority.
        #expect(db.startupReadReceipt == generation)
        db.db = sql
        #expect(db.startupReadReceipt == nil)
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: latestA))
        store.clear()
        #expect(!store.hasLoadedMessages(sessionID: a))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: a, visitID: latestA))
    }

    @Test("Removing the last row and appending a new first row cannot resurrect completed local history")
    @MainActor
    func emptyFeedDoesNotRevive() throws {
        let db = DatabaseManager.createInMemory()
        let home = try OwnedPassiveFixtureDirectory.absentChild("passive-empty-" + UUID().uuidString)
        let root = home.appendingPathComponent("project").path
        let session = "synthetic-empty-revival"
        try db.insertProject(id: root, name: "Fixture", path: root)
        try db.insertSession(id: session, projectId: root, title: "Fixture", directory: root)
        try db.insertMessage(id: "old", sessionId: session, role: "user", content: "old")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic deferred writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
                                 initialRenderAppearance: (.black, true), initialAppTheme: .paper)
        store.loadFromDatabase(sessionId: session, limit: 60)
        let visit = store.partsHydrationVisitID
        try #require(store.hasCompletedPassiveLocalHistory(sessionID: session, visitID: visit))
        try #require(store.remove(id: "old"))
        #expect(store.messages.isEmpty && !store.hasCompletedPassiveLocalHistory(sessionID: session, visitID: visit))
        // These are ordinary synthetic store methods on isolated in-memory SQLite, not a model call.
        store.append(.init(id: "new", role: .user, content: "new", isFinished: true), to: session)
        #expect(store.messages.map(\.id) == ["new"])
        #expect(try db.getMessageTail(sessionId: session, take: 60).map(\.id) == ["new"])
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: session, visitID: visit))
        store.loadFromDatabase(sessionId: session, limit: 60)
        #expect(store.hasCompletedPassiveLocalHistory(sessionID: session, visitID: visit))
    }

    @Test("A canonically equivalent but byte-distinct selected session cannot borrow a cached opening")
    @MainActor
    func canonicalAliasCannotBorrow() throws {
        let db = DatabaseManager.createInMemory()
        let home = try OwnedPassiveFixtureDirectory.absentChild("passive-alias-" + UUID().uuidString)
        let root = home.appendingPathComponent("project").path
        let nfc = "synthetic-Caf\u{e9}", nfd = "synthetic-Cafe\u{301}"
        try #require(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        try db.insertProject(id: root, name: "Fixture", path: root)
        for (session, id) in [(nfc, "nfc-row"), (nfd, "nfd-row")] {
            try db.insertSession(id: session, projectId: root, title: id, directory: root)
            try db.insertMessage(id: id, sessionId: session, role: "user", content: id)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true), initialAppTheme: .paper)
        store.loadFromDatabase(sessionId: nfc, limit: 60)
        let visit = store.partsHydrationVisitID
        try #require(store.hasCompletedPassiveLocalHistory(sessionID: nfc, visitID: visit))
        store.currentSessionID = nfd
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: nfd, visitID: store.partsHydrationVisitID))
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: nfc, visitID: store.partsHydrationVisitID))
        // Even invoking the existing local read against the equivalent dictionary
        // lookup must not authorize the other feed's completed receipt.
        store.loadFromDatabase(sessionId: nfd, limit: 60)
        #expect(!store.hasCompletedPassiveLocalHistory(sessionID: nfd, visitID: store.partsHydrationVisitID))
        #expect(try db.getMessageTail(sessionId: nfc, take: 60).map(\.id) == ["nfc-row"])
        #expect(try db.getMessageTail(sessionId: nfd, take: 60).map(\.id) == ["nfd-row"])
    }
}
