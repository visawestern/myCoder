import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderCore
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


    @Test("An aggregate-omitted row can recover only its exact bounded prose, not heavy payload or adjacent rows")
    func individualVisibleRowRead() throws {
        let (db, sql) = try individualReadFixture()
        let target = "answer-é"
        let alias = target.decomposedStringWithCanonicalMapping
        try #require(target == alias && !target.utf8.elementsEqual(alias.utf8))
        let text = String(repeating: "a", count: 300_000)
        let large = String(repeating: "x", count: 524_289)
        try db.insertMessage(id: target, sessionId: "chat", role: "assistant", content: "fallback")
        try db.insertMessagePart(id: "visible-1", messageId: target, type: "text", content: text, sequenceOrder: 0)
        try db.insertMessagePart(id: "visible-2", messageId: target, type: "text", content: "second", sequenceOrder: 1)
        try db.insertMessagePart(id: "hidden-image", messageId: target, type: "image", content: large, sequenceOrder: 2)
        try db.insertMessage(id: "corrupt", sessionId: "chat", role: "assistant", content: text)
        try sql.run("UPDATE messages SET content = CAST(? AS TEXT) WHERE id = 'corrupt'",
                    Blob(bytes: [UInt8](repeating: 0xff, count: 300_000)))
        try db.insertMessage(id: alias, sessionId: "chat", role: "assistant", content: text)
        try db.insertMessage(id: "oversize", sessionId: "chat", role: "assistant", content: large)
        try db.insertMessage(id: "empty", sessionId: "chat", role: "assistant", content: "")
        try sql.execute("UPDATE messages SET created_at = 42")
        try sql.execute("PRAGMA query_only = ON")
        let interval = try openIndividualRead(db)
        let page = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 6))
        #expect(exactIDs(page.rows.map(\.position.id), ["request", target, "corrupt", alias, "oversize", "empty"]))
        let omitted = try #require(page.rows.first { $0.position.id.utf8.elementsEqual(target.utf8) })
        let admitted = try #require(page.rows.first { $0.position.id.utf8.elementsEqual(alias.utf8) })
        let corrupt = try #require(page.rows.first { $0.position.id == "corrupt" })
        let oversized = try #require(page.rows.first { $0.position.id == "oversize" })
        #expect(omitted.fallback == nil && omitted.textParts.isEmpty && omitted.canReadVisibleTextIndividually)
        #expect(admitted.fallback == text && !admitted.canReadVisibleTextIndividually)
        #expect(!oversized.canReadVisibleTextIndividually && oversized.fallback == nil)
        #expect(page.rows.last?.canReadVisibleTextIndividually == false)
        #expect(corrupt.fallback == nil && corrupt.canReadVisibleTextIndividually)
        let recovered = try #require(try db.readPassiveVisualHistoryRow(interval: interval, receipt: omitted.receipt))
        #expect(recovered.receipt == omitted.receipt && recovered.index == omitted.index)
        #expect(recovered.position.id.utf8.elementsEqual(target.utf8))
        #expect(recovered.fallback == "fallback" && recovered.textParts == [text, "second"])
        #expect(recovered.needsMaterialization && !recovered.canReadVisibleTextIndividually)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: corrupt.receipt) == nil)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: admitted.receipt) == nil)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: oversized.receipt) == nil)
        try rejectInvalidIndividualReceipts(db, interval: interval, omitted: omitted, alias: alias, oversized: oversized)
        let unchanged = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 6))
        #expect(unchanged.rows.map(\.receipt) == page.rows.map(\.receipt))
        #expect(unchanged.rows[1].fallback == nil && unchanged.rows[1].canReadVisibleTextIndividually)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 6)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        try sql.execute("PRAGMA query_only = OFF")
        try sql.run("UPDATE messages SET content = ? WHERE id = ?", "changed", target)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: omitted.receipt) == nil)
    }

    @Test("Actual text-part admission limit is independent for one explicitly readable row")
    func individualPartBudget() throws {
        let (db, sql) = try individualReadFixture()
        for (id, count) in [("omitted", 300), ("full", 512), ("oversize", 513)] {
            try db.insertMessage(id: id, sessionId: "chat", role: "assistant", content: "")
            for i in 0..<count {
                try db.insertMessagePart(id: "\(id)-\(i)", messageId: id, type: "text",
                    content: "\(i)", sequenceOrder: i)
            }
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        try sql.execute("PRAGMA query_only = ON")
        let interval = try openIndividualRead(db)
        let page = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older))
        let omitted = try #require(page.rows.first { $0.position.id == "omitted" })
        let full = try #require(page.rows.first { $0.position.id == "full" })
        let oversized = try #require(page.rows.first { $0.position.id == "oversize" })
        #expect(omitted.canReadVisibleTextIndividually && omitted.textParts.isEmpty)
        #expect(!full.canReadVisibleTextIndividually && full.textParts == (0..<512).map(String.init))
        #expect(!oversized.canReadVisibleTextIndividually && oversized.textParts.isEmpty)
        let recovered = try #require(try db.readPassiveVisualHistoryRow(interval: interval, receipt: omitted.receipt))
        #expect(recovered.receipt == omitted.receipt && recovered.textParts == (0..<300).map(String.init))
        #expect(!recovered.needsMaterialization && !recovered.canReadVisibleTextIndividually)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: oversized.receipt) == nil)
        #expect(try sql.scalar("SELECT COUNT(*) FROM message_parts") as? Int64 == 1325)
    }


    @Test("Adjacent visual prefix verifies a metadata-only exact canonical tail and fences prepared navigation")
    func adjacentVisualPrefixAndAdmission() throws {
        let (db, sql, resident) = try adjacentFixture(aliasAcrossBoundary: false)
        // This invalid resident body would fail an overlapping payload read.
        // The new metadata proof must never read it while fetching the predecessor.
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id = 'reply-109'")
        try sql.execute("PRAGMA query_only = ON")
        let interval = try openIndividualRead(db)
        #expect(interval.rowCount == 111)
        #expect(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 60) == nil)
        let result = try #require(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
            residentSuffix: resident, residentWindowStart: 51, rowLimit: 40))
        #expect(result.receipt.rowCount == 40 && result.receipt.residentWindowStart == 51)
        #expect(result.page.rows.map(\.position.id) == (10..<50).map { "reply-\($0)" })
        #expect(result.page.rows.map(\.index) == Array(11..<51))
        #expect(result.page.rows.allSatisfy { $0.fallback == "saved" })
        try checkAdjacentAdmission(db, interval: interval, result: result, resident: resident)
        #expect(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
            residentSuffix: resident, residentWindowStart: 50, rowLimit: 40) == nil)
        #expect(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
            residentSuffix: Array(resident.reversed()), residentWindowStart: 51, rowLimit: 40) == nil)
        #expect(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
            residentSuffix: resident, residentWindowStart: 51, rowLimit: 41) == nil)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 111)
        try sql.execute("PRAGMA query_only = OFF")
        try sql.run("UPDATE messages SET content = 'changed' WHERE id = 'reply-10'")
        let prefix = result.page.rows.map { PassiveVisualHistoryResidentKey(id: $0.position.id, role: $0.role) }
        #expect(!(try db.authorizesPassiveVisualHistoryPreparedPage(interval: interval, receipt: result.receipt,
            currentResident: resident, currentWindowStart: 51, preparedPrefix: prefix,
            preparedStart: 51, preparedHasMore: true)))
    }

    @Test("Ordinary inline reads only bounded positional receipts before the single owned lite read")
    func receiptOnlyPredecessorsDoNotSelectMessageOrPartPayload() throws {
        let (db, sql, resident) = try adjacentFixture(aliasAcrossBoundary: false)
        let interval = try openIndividualRead(db)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/fixture"))
        try sql.execute("PRAGMA query_only = ON")

        let (adjacent, older) = try withoutInlinePreviewPayloadAccess(sql) {
            let first = try #require(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
                residentSuffix: resident, residentWindowStart: 51, rowLimit: 40, includePreviewText: false))
            let cursor = try #require(first.page.olderCursor)
            let older = try #require(try db.readPassiveVisualHistoryPage(interval: interval,
                direction: .older, cursor: cursor, rowLimit: 40, includePreviewText: false))
            return (first, older)
        }

        #expect(adjacent.page.rows.map(\.index) == Array(11..<51))
        #expect(older.rows.map(\.index) == Array(0..<11))
        for row in older.rows + adjacent.page.rows {
            #expect(row.fallback == nil && row.textParts.isEmpty && row.needsMaterialization)
            #expect(!row.canReadVisibleTextIndividually)
        }
        let receipts = adjacent.page.rows.map(\.receipt)
        let materialized = try #require(try bridge.inlineHistoryMessages(interval: interval, receipts: receipts))
        #expect(materialized.map(\.id) == (10..<50).map { "reply-\($0)" })
        #expect(materialized.allSatisfy { $0.content == "saved" })
        #expect(try bridge.inlineHistoryMessages(interval: interval, receipts: Array(receipts.reversed())) == nil)
    }

    @Test("The ordinary lite read denies malformed UTF-8 and NUL in both fallback and text parts",
          arguments: [false, true], [[UInt8(0xff)], [UInt8(0x61), 0, 0x62]])
    func malformedInlineTextIsRejected(inPart: Bool, bytes: [UInt8]) throws {
        let (db, sql, resident) = try adjacentFixture(aliasAcrossBoundary: false)
        let damaged = Blob(bytes: bytes)
        if inPart {
            try db.insertMessagePart(id: "invalid-inline-part", messageId: "reply-10", type: "text",
                                     content: "temporary", sequenceOrder: 0)
            try sql.run("UPDATE message_parts SET content = CAST(? AS TEXT) WHERE id = 'invalid-inline-part'", damaged)
        } else {
            try sql.run("UPDATE messages SET content = CAST(? AS TEXT) WHERE id = 'reply-10'", damaged)
        }
        let interval = try openIndividualRead(db)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/fixture"))
        try sql.execute("PRAGMA query_only = ON")
        let adjacent = try withoutInlinePreviewPayloadAccess(sql) {
            try #require(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
                residentSuffix: resident, residentWindowStart: 51, rowLimit: 40, includePreviewText: false))
        }
        #expect(adjacent.receipt.rowCount == 40)
        #expect(try bridge.inlineHistoryMessages(interval: interval, receipts: adjacent.page.rows.map(\.receipt)) == nil)
    }

    @Test("The ordinary lite read preserves exact Unicode and empty text, without expanding hidden part payload")
    func validInlineTextKeepsExactBytesAndDeferredParts() throws {
        let (db, sql, resident) = try adjacentFixture(aliasAcrossBoundary: false)
        let fallback = "é / e\u{0301} 🐱"
        let text = "再見 e\u{0301} 🌿"
        let result = "fixture saved result"
        try sql.run("UPDATE messages SET content = ? WHERE id = 'reply-10'", fallback)
        try sql.run("UPDATE messages SET content = '' WHERE id = 'reply-11'")
        for (index, item) in [("text", text), ("reasoning", "hidden reasoning"),
            ("compiled_context", "hidden context"), ("image", "hidden image")].enumerated() {
            try db.insertMessagePart(id: "strict-part-\(index)", messageId: "reply-10", type: item.0,
                                     content: item.1, sequenceOrder: index)
        }
        try db.insertMessagePart(id: "strict-part-4", messageId: "reply-10", type: "tool_call",
            toolName: "fixture", toolArgs: "fixture args", toolResult: result, toolCallId: "fixture-call", sequenceOrder: 4)
        try db.insertMessagePart(id: "strict-empty", messageId: "reply-11", type: "text", content: "", sequenceOrder: 0)
        let interval = try openIndividualRead(db)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/fixture"))
        try sql.execute("PRAGMA query_only = ON")
        let adjacent = try withoutInlinePreviewPayloadAccess(sql) {
            try #require(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
                residentSuffix: resident, residentWindowStart: 51, rowLimit: 40, includePreviewText: false))
        }
        let rows = try #require(try bridge.inlineHistoryMessages(interval: interval, receipts: adjacent.page.rows.map(\.receipt)))
        #expect(rows.map(\.id) == (10..<50).map { "reply-\($0)" })
        let first = try #require(rows.first)
        let empty = try #require(rows.dropFirst().first)
        #expect(first.content.utf8.elementsEqual(fallback.utf8) && empty.content.isEmpty)
        try #require(first.parts.count == 5 && empty.parts.count == 1)
        guard case let .text(visible) = first.parts[0],
              case let .reasoning(reasoning) = first.parts[1],
              case let .compiledContext(context) = first.parts[2],
              case let .image(base64, _) = first.parts[3],
              case let .toolCall(name, args, body, callID) = first.parts[4],
              case let .text(emptyText) = empty.parts[0] else {
            Issue.record("Unexpected inline lite part shape")
            return
        }
        #expect(visible.utf8.elementsEqual(text.utf8) && emptyText.isEmpty)
        #expect(reasoning.isEmpty && context.isEmpty && base64.isEmpty)
        #expect(name == "fixture" && args == "{}" && body == nil && callID == "fixture-call")
        #expect(first.toolResultMeta["fixture-call"]?.hasStoredResult == true)
        #expect(first.toolResultMeta["fixture-call"]?.length == result.count)
        #expect(first.litePartRecordIDs == (0..<5).map { "strict-part-\($0)" })
        #expect(empty.litePartRecordIDs == ["strict-empty"])
    }

    /// SQLite itself denies prose or any parts query during the receipt-only read.
    private func withoutInlinePreviewPayloadAccess<T>(_ sql: Connection, _ read: () throws -> T) throws -> T {
        let status = sqlite3_set_authorizer(sql.handle, { _, operation, rawTable, rawColumn, _, _ in
            guard operation == SQLITE_READ, let rawTable else { return SQLITE_OK }
            let table = String(cString: rawTable)
            if table == "message_parts" { return SQLITE_DENY }
            guard table == "messages", let rawColumn else { return SQLITE_OK }
            return ["content", "reasoning"].contains(String(cString: rawColumn)) ? SQLITE_DENY : SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        return try read()
    }

    @Test("Canonical-equivalent sibling IDs across the adjacent seam cannot enter the existing canonical APIs")
    func adjacentCanonicalAliasDenied() throws {
        let (db, sql, resident) = try adjacentFixture(aliasAcrossBoundary: true)
        let interval = try openIndividualRead(db)
        try sql.execute("PRAGMA query_only = ON")
        #expect(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval,
            residentSuffix: resident, residentWindowStart: 51, rowLimit: 40) == nil)
        // The separate passive viewer still retains both real exact IDs.
        let tail = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older, rowLimit: 60))
        let older = try #require(try db.readPassiveVisualHistoryPage(interval: interval, direction: .older,
            cursor: tail.olderCursor, rowLimit: 40))
        let first = try #require(older.rows.last?.position.id)
        let second = try #require(tail.rows.first?.position.id)
        #expect(first == second && !first.utf8.elementsEqual(second.utf8))
    }

    private func adjacentFixture(aliasAcrossBoundary: Bool)
        throws -> (DatabaseManager, Connection, [PassiveVisualHistoryResidentKey]) {
        let (db, sql) = try individualReadFixture()
        var keys: [PassiveVisualHistoryResidentKey] = []
        for index in 0..<110 {
            let id: String
            if aliasAcrossBoundary && index == 49 { id = "seam-é" }
            else if aliasAcrossBoundary && index == 50 { id = "seam-e\u{0301}" }
            else { id = "reply-\(index)" }
            try db.insertMessage(id: id, sessionId: "chat", role: "assistant", content: "saved")
            keys.append(.init(id: id, role: "assistant"))
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        return (db, sql, Array(keys.suffix(60)))
    }

    private func checkAdjacentAdmission(
        _ db: DatabaseManager, interval: PassiveVisualHistoryInterval,
        result: PassiveVisualHistoryStoredAdjacentPrefix, resident: [PassiveVisualHistoryResidentKey]
    ) throws {
        let prefix = result.page.rows.map { PassiveVisualHistoryResidentKey(id: $0.position.id, role: $0.role) }
        func admitted(_ expected: [PassiveVisualHistoryResidentKey], current: [PassiveVisualHistoryResidentKey]? = nil,
                      start: Int = 51, more: Bool = true) throws -> Bool {
            try db.authorizesPassiveVisualHistoryPreparedPage(interval: interval, receipt: result.receipt,
                currentResident: current ?? resident, currentWindowStart: 51, preparedPrefix: expected,
                preparedStart: start, preparedHasMore: more)
        }
        #expect(try admitted(prefix))
        #expect(!(try admitted(Array(prefix.dropFirst()))))
        #expect(!(try admitted(Array(prefix.reversed()))))
        var wrong = prefix
        wrong[0] = .init(id: "foreign", role: prefix[0].role)
        #expect(!(try admitted(wrong)))
        wrong[0] = .init(id: prefix[0].id, role: "user")
        #expect(!(try admitted(wrong)))
        #expect(!(try admitted(prefix, current: Array(resident.reversed()))))
        #expect(!(try admitted(prefix, start: 50)))
        #expect(!(try admitted(prefix, more: false)))
        let reopened = try openIndividualRead(db)
        #expect(!(try db.authorizesPassiveVisualHistoryPreparedPage(interval: reopened, receipt: result.receipt,
            currentResident: resident, currentWindowStart: 51, preparedPrefix: prefix,
            preparedStart: 51, preparedHasMore: true)))
    }

    private func individualReadFixture() throws -> (DatabaseManager, Connection) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        try db.insertSession(id: "chat", projectId: "fixture", title: "Fixture", directory: "/fixture")
        try db.insertMessage(id: "request", sessionId: "chat", role: "user", content: "question")
        return (db, sql)
    }

    private func openIndividualRead(_ db: DatabaseManager) throws -> PassiveVisualHistoryInterval {
        let generation = try #require(db.startupReadReceipt)
        return try #require(try db.openPassiveVisualHistory(sessionID: "chat", projectRoot: "/fixture",
            sessionDirectory: "/fixture", expectedGeneration: generation))
    }

    private func rejectInvalidIndividualReceipts(
        _ db: DatabaseManager, interval: PassiveVisualHistoryInterval, omitted: PassiveVisualHistoryStoredRow,
        alias: String, oversized: PassiveVisualHistoryStoredRow
    ) throws {
        let otherOpening = try openIndividualRead(db)
        #expect(try db.readPassiveVisualHistoryRow(interval: otherOpening, receipt: omitted.receipt) == nil)
        // A real sibling with canonically equivalent ID is not this exact key.
        // Internal test forging cannot bypass byte-exact SQL ownership or budgets.
        let forgedAlias = PassiveVisualHistoryRowReceipt(position: .init(id: alias,
            createdAt: omitted.position.createdAt, rowID: omitted.position.rowID), index: omitted.index,
            intervalID: interval.intervalID, allowsIndividualRead: true)
        #expect(forgedAlias != omitted.receipt)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: forgedAlias) == nil)
        let forgedBudget = PassiveVisualHistoryRowReceipt(position: oversized.position, index: oversized.index,
            intervalID: interval.intervalID, allowsIndividualRead: true)
        #expect(try db.readPassiveVisualHistoryRow(interval: interval, receipt: forgedBudget) == nil)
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
