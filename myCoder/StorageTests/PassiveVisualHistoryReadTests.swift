import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Passive visible saved-history interval")
struct PassiveVisualHistoryReadTests {
    @Test("Ten full mixed-outcome requests form one logical interval; exact keyset pages cross an 80-row reply")
    func latestTenAndBidirectionalPages() throws {
        let (db, expected, anchors) = try fixture()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try sql.execute("PRAGMA query_only = ON")
        let interval = try #require(try db.openPassiveVisualHistory(sessionID: "chat", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                                   expectedGeneration: generation))
        #expect(interval.rowCount == 106 && interval.userAnchors.count == 10)
        #expect(exactIDs(interval.userAnchors.map(\.id), anchors))
        #expect(interval.precedingUser?.id == "u2")
        #expect(interval.lower?.id == expected.first && interval.upper?.id == expected.last)

        let tail = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 21))
        #expect(tail.rows.count == 21 && tail.newerCursor == nil)
        #expect(tail.rows.first?.role == "assistant")
        #expect(tail.rows.last?.finished == false)
        #expect(tail.rows.last?.needsMaterialization == true)
        let allRows = try collectOlder(db, interval: interval, tail: tail)
        #expect(exactIDs(allRows.map(\.position.id), expected))
        #expect(allRows.map(\.index) == Array(0..<expected.count))
        #expect(allRows.allSatisfy { $0.position.createdAt == 42 })
        #expect(allRows.map(\.position.rowID) == allRows.map(\.position.rowID).sorted())
        let failed = try #require(allRows.first { $0.position.id == "u8-a1" })
        #expect(failed.finished && failed.fallback == "synthetic failure")
        let stopped = try #require(allRows.first { $0.position.id == "u9-a1" })
        #expect(stopped.finished && stopped.hasMetadata && stopped.needsMaterialization)
        let imageUser = try #require(allRows.first { $0.position.id == "u11" })
        #expect(imageUser.needsMaterialization && imageUser.fallback == "")
        #expect(allRows.map(\.position.id).contains("u10") && !allRows.map(\.position.id).contains("u10-a0"))

        // The cursor for a page boundary is an exact keyset, not an OFFSET.
        let older = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older,
            cursor: tail.olderCursor, rowLimit: 17))
        let newer = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .newer,
            cursor: older.newerCursor, rowLimit: 21))
        #expect(exactIDs(newer.rows.map(\.position.id), tail.rows.map(\.position.id)))
        #expect(newer.rows.map(\.index) == tail.rows.map(\.index))
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages WHERE session_id = 'chat'") as? Int64 == 116)
    }

    @Test("Only the selected viewport's bounded prose is materialized; oversize and other parts retain keys")
    func viewportBudgetAndMalformedOlderPayload() throws {
        let (db, _, _) = try fixture()
        let sql = try #require(db.db)
        // This selected row is older than the initial tail. If all ten chains'
        // bodies were eagerly read or budgeted, the initial page would fail.
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id='u3'")
        let oversize = String(repeating: "x", count: 524_289)
        try sql.run("UPDATE messages SET content = ? WHERE id = 'u12-a0'", oversize)
        try db.insertMessagePart(id: "text-one", messageId: "u12-a78", type: "text",
                                 content: "one", sequenceOrder: 0)
        try db.insertMessagePart(id: "text-two", messageId: "u12-a78", type: "text",
                                 content: "two", sequenceOrder: 1)
        try db.insertMessagePart(id: "hidden-image", messageId: "u12-a78", type: "image",
                                 content: oversize, sequenceOrder: 2)
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let interval = try #require(try db.openPassiveVisualHistory(sessionID: "chat", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                                   expectedGeneration: generation))
        let tail = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 60))
        let text = try #require(tail.rows.first { $0.position.id == "u12-a78" })
        #expect(text.textParts == ["one", "two"] && text.needsMaterialization)
        #expect(tail.rows.allSatisfy { ($0.fallback?.utf8.count ?? 0) < oversize.utf8.count })
        let second = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older,
            cursor: tail.olderCursor, rowLimit: 20))
        let large = try #require(second.rows.first { $0.position.id == "u12-a0" })
        #expect(large.fallback == nil && large.needsMaterialization)
        #expect(second.rows.contains { $0.fallback != nil })
        // The malformed earlier body is rejected only when its page is
        // explicitly requested; the interval itself and other pages survived.
        #expect(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older,
            cursor: second.olderCursor, rowLimit: 60) == nil)
        #expect(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 61) == nil)
    }

    @Test("Directory, connection generation, exact cursor interval and write epoch reject stale and foreign reads")
    func staleScopeAndExternalWrite() throws {
        let scratch = try TestDatabaseScratch.directory("passive-history-source")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        for session in ["a", "b"] {
            try db.insertSession(id: session, projectId: "fixture", title: session, directory: "/fixture")
            for i in 0..<3 {
                try db.insertMessage(id: "\(session)-\(i)", sessionId: session, role: "user", content: "fixture")
            }
        }
        let generation = try #require(db.startupReadReceipt)
        #expect(try db.openPassiveVisualHistory(sessionID: "a", projectRoot: "/fixture", sessionDirectory: "/wrong",
                                                expectedGeneration: generation) == nil)
        let a = try #require(try db.openPassiveVisualHistory(sessionID: "a", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                            expectedGeneration: generation))
        let b = try #require(try db.openPassiveVisualHistory(sessionID: "b", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                            expectedGeneration: generation))
        let tail = try #require(try db.readPassiveVisualHistoryPage(interval: a, direction: .older, rowLimit: 1))
        let cursor = try #require(tail.olderCursor)
        #expect(try db.readPassiveVisualHistoryPage(interval: b, direction: .older, cursor: cursor) == nil)

        let other = try Connection(url.path)
        try other.run("UPDATE messages SET content = ? WHERE id = ?", "changed", "a-0")
        #expect(try db.readPassiveVisualHistoryPage(interval: a, direction: .older, cursor: cursor) == nil)
        let reopened = try #require(try db.openPassiveVisualHistory(sessionID: "a", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                                   expectedGeneration: generation))
        #expect(try db.readPassiveVisualHistoryPage(interval: reopened, direction: .older, cursor: cursor) == nil)
        try db.insertMessage(id: "a-new", sessionId: "a", role: "user", content: "new")
        #expect(try db.readPassiveVisualHistoryPage(interval: reopened, direction: .older) == nil)
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(try db.openPassiveVisualHistory(sessionID: "a", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                expectedGeneration: generation) == nil)
    }

    @Test("Exact persisted project ownership rejects wrong and normalized-alias roots; empty and no-user ranges stay valid")
    func projectOwnershipAndShortRanges() throws {
        let db = DatabaseManager.createInMemory()
        let root = "/fixture-é"
        let alias = root.decomposedStringWithCanonicalMapping
        try #require(root == alias && !root.utf8.elementsEqual(alias.utf8))
        try db.insertProject(id: "owner", name: "Fixture", path: root)
        for session in ["empty", "orphan", "short"] {
            try db.insertSession(id: session, projectId: "owner", title: session, directory: "/nested")
        }
        try db.insertMessage(id: "no-user", sessionId: "orphan", role: "assistant", content: "orphan")
        try db.insertMessage(id: "prefix", sessionId: "short", role: "system", content: "prefix")
        try db.insertMessage(id: "user", sessionId: "short", role: "user", content: "request")
        try db.insertMessage(id: "assistant", sessionId: "short", role: "assistant", content: "answer")
        let generation = try #require(db.startupReadReceipt)
        for invalid in [alias, "/wrong", "/nested"] {
            #expect(try db.openPassiveVisualHistory(sessionID: "short", projectRoot: invalid,
                sessionDirectory: "/nested", expectedGeneration: generation) == nil)
        }
        let empty = try #require(try db.openPassiveVisualHistory(sessionID: "empty", projectRoot: root,
            sessionDirectory: "/nested", expectedGeneration: generation))
        #expect(empty.rowCount == 0 && empty.lower == nil && empty.upper == nil && empty.userAnchors.isEmpty)
        let emptyPage = try #require(try db.readPassiveVisualHistoryPage(interval: empty, direction: .older))
        #expect(emptyPage.rows.isEmpty && emptyPage.olderCursor == nil && emptyPage.newerCursor == nil)
        let orphan = try #require(try db.openPassiveVisualHistory(sessionID: "orphan", projectRoot: root,
            sessionDirectory: "/nested", expectedGeneration: generation))
        #expect(orphan.rowCount == 1 && orphan.userAnchors.isEmpty)
        let short = try #require(try db.openPassiveVisualHistory(sessionID: "short", projectRoot: root,
            sessionDirectory: "/nested", expectedGeneration: generation))
        #expect(short.rowCount == 3 && short.lower?.id == "prefix" && short.userAnchors.map(\.id) == ["user"])

        let sql = try #require(db.db)
        try sql.run("INSERT INTO session_routes(session_id,project_path,updated_at) VALUES(?,?,?)",
                    "short", "/wrong", Int64(42))
        #expect(try db.openPassiveVisualHistory(sessionID: "short", projectRoot: root,
            sessionDirectory: "/nested", expectedGeneration: generation) == nil)
        try sql.run("UPDATE session_routes SET project_path = ? WHERE session_id = ?", root, "short")
        #expect(try db.openPassiveVisualHistory(sessionID: "short", projectRoot: root,
            sessionDirectory: "/nested", expectedGeneration: generation) != nil)

        // Existing global standalone ownership uses a reserved key, not a
        // fabricated project path. A real stored directory still has to match.
        try db.insertSession(id: "standalone-chat", projectId: "standalone", title: "Standalone",
                             directory: "standalone")
        try db.insertMessage(id: "standalone-user", sessionId: "standalone-chat", role: "user", content: "saved")
        #expect(try db.openPassiveVisualHistory(sessionID: "standalone-chat", projectRoot: "/nested",
            sessionDirectory: "standalone", expectedGeneration: generation) == nil)
        let standalone = try #require(try db.openPassiveVisualHistory(sessionID: "standalone-chat",
            projectRoot: "standalone", sessionDirectory: "standalone", expectedGeneration: generation))
        #expect(standalone.rowCount == 1 && standalone.projectRoot == "standalone")
    }

    @Test("A 4000-row old history uses the same bounded viewport over the logical latest ten")
    func longHistoryLogicalScopeRemainsBounded() throws {
        let db = DatabaseManager.createInMemory()
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        try db.insertSession(id: "large", projectId: "fixture", title: "Large", directory: "/fixture")
        let sql = try #require(db.db)
        try sql.transaction(.deferred) {
            for i in 0..<2000 {
                try db.insertMessage(id: "q\(i)", sessionId: "large", role: "user", content: "question")
                try db.insertMessage(id: "a\(i)", sessionId: "large", role: "assistant", content: "answer")
            }
        }
        // Outside the ten groups; not even a valid UTF-8 body.
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id='q0'")
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let interval = try #require(try db.openPassiveVisualHistory(sessionID: "large", projectRoot: "/fixture", sessionDirectory: "/fixture",
                                                                   expectedGeneration: generation))
        #expect(interval.rowCount == 20 && interval.userAnchors.map(\.id) == (1990..<2000).map { "q\($0)" })
        let page = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 11))
        #expect(page.rows.count == 11 && page.rows.first?.position.id == "a1994")
        #expect(page.rows.map(\.index) == Array(9..<20))
        #expect(page.rows.last?.position.id == "a1999" && page.olderCursor != nil)
        #expect(page.rows.allSatisfy { $0.fallback != nil })
    }

    private func collectOlder(_ db: DatabaseManager, interval: PassiveVisualHistoryInterval,
                              tail: PassiveVisualHistoryStoredPage) throws -> [PassiveVisualHistoryStoredRow] {
        var accepted = tail.rows
        var next = tail.olderCursor
        for _ in 0..<10 {
            guard let cursor = next else { break }
            let page = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older,
                cursor: cursor, rowLimit: 23))
            #expect(page.rows.count <= 23)
            accepted = page.rows + accepted
            next = page.olderCursor
        }
        try #require(next == nil)
        return accepted
    }

    private func exactIDs(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    private func fixture() throws -> (DatabaseManager, [String], [String]) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        for session in ["chat", "foreign"] {
            try db.insertSession(id: session, projectId: "fixture", title: session, directory: "/fixture")
        }
        try db.insertMessage(id: "prefix", sessionId: "chat", role: "assistant", content: "unanchored")
        var groups: [[String]] = []
        for i in 0..<13 {
            let id: String
            switch i {
            case 6: id = "u6-é"
            case 7: id = "u6-e\u{0301}"
            default: id = "u\(i)"
            }
            try db.insertMessage(id: id, sessionId: "chat", role: "user", content: i == 11 ? "" : "question")
            if i == 11 {
                try db.insertMessagePart(id: "fixture-image", messageId: id, type: "image",
                                         content: "synthetic image", sequenceOrder: 0)
            }
            try db.insertMessage(id: "foreign-\(i)", sessionId: "foreign", role: "user", content: "different")
            var group = [id]
            let replies = i == 12 ? 80 : (i == 10 ? 0 : 2)
            for j in 0..<replies {
                let answer = "\(id)-a\(j)"
                let stopped = i == 9 && j == 1
                let finished = !(i == 12 && j == 79)
                try db.insertMessage(id: answer, sessionId: "chat", role: "assistant",
                    content: i == 8 && j == 1 ? "synthetic failure" : "reply \(j)",
                    reasoning: finished ? nil : "unseen reasoning",
                    metadata: stopped ? "{\"wasInterrupted\":true}" : nil, isFinished: finished)
                group.append(answer)
            }
            groups.append(group)
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        return (db, Array(groups.suffix(10).joined()), groups.suffix(10).compactMap(\.first))
    }
}
