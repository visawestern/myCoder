import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Metadata-only ordinary saved-history navigation")
struct PassiveOrdinaryNavigationReadTests {
    @Test("Ordinary predecessor authority does not read either resident or earlier saved bodies")
    func metadataOnlyOrdinaryPredecessor() throws {
        let (db, sql, keys) = try fixture(long: true)
        // Actual malformed text in both the existing tail and its predecessor
        // would fail an ordinary bounded payload preview. The metadata-only
        // navigation plan must still prove exact actual keys, not decode them.
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id = 'reply-109'")
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id = 'reply-49'")
        try sql.execute("PRAGMA query_only = ON")
        let interval = try opening(db)
        let resident = Array(keys.suffix(60))
        #expect(interval.rowCount == 111 && interval.userAnchors.count == 1)
        #expect(try db.readPassiveVisualHistoryAdjacentPrefix(interval: interval, residentSuffix: resident,
            residentWindowStart: 51) == nil)
        let plan = try #require(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: 51))
        guard case .preceding(let receipt) = plan else {
            Issue.record("Expected a metadata-only predecessor receipt")
            return
        }
        #expect(receipt.rowCount == 40 && receipt.residentWindowStart == 51)
        #expect(receipt.predecessorIDs == (10..<50).map { "reply-\($0)" })
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: Array(resident.reversed()), residentWindowStart: 51) == nil)
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: 50) == nil)
        var wrongRole = resident
        wrongRole[0] = .init(id: resident[0].id, role: "user")
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: wrongRole, residentWindowStart: 51) == nil)
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: 51, rowLimit: 41) == nil)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == Int64(keys.count))
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        try sql.execute("PRAGMA query_only = OFF")
        try sql.run("UPDATE messages SET content = 'changed' WHERE id = 'reply-49'")
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: 51) == nil)
    }

    @Test("A short resident tail proves the latest-ten lower anchor without a predecessor or hide command")
    func exactCompleteResidentBoundary() throws {
        let (db, sql, keys) = try fixture(long: false)
        try sql.execute("PRAGMA query_only = ON")
        let interval = try opening(db)
        #expect(interval.rowCount == 20 && interval.userAnchors.count == 10)
        let fullPlan = try #require(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: keys, residentWindowStart: 0))
        guard case .complete(let lower) = fullPlan else {
            Issue.record("Expected all latest-ten rows already in the resident tail")
            return
        }
        #expect(lower == 4 && keys[lower].id == "request-2")
        let latestPlan = try #require(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: Array(keys.suffix(20)), residentWindowStart: 4))
        guard case .complete(let exactLower) = latestPlan else {
            Issue.record("Expected exact latest-ten resident boundary")
            return
        }
        #expect(exactLower == 0)
    }

    @Test("A long latest-ten interval cannot exceed the ordinary navigation receipt's hard resident cap")
    func combinedResidentLimit() throws {
        let (db, sql, keys) = try fixture(long: true, replyCount: 160)
        try sql.execute("PRAGMA query_only = ON")
        let interval = try opening(db)
        #expect(interval.rowCount == 161)
        let plan = try #require(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: Array(keys.suffix(120)), residentWindowStart: 41))
        guard case .preceding(let receipt) = plan else {
            Issue.record("A bounded ten-row page is still available")
            return
        }
        #expect(receipt.rowCount == 10 && receipt.predecessorIDs == (30..<40).map { "reply-\($0)" })
        // More logical rows remain, but the new bounded path cannot claim
        // completion or issue additional authority at its resident ceiling.
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: Array(keys.suffix(130)), residentWindowStart: 31) == nil)
        #expect(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: Array(keys.suffix(131)), residentWindowStart: 30) == nil)
    }

    @Test("An exact previous page continues beyond 130 with only adjacent saved keys")
    func continuedMetadataFrontier() throws {
        let (db, sql, keys) = try fixture(long: true, replyCount: 205)
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id IN ('reply-200', 'reply-49')")
        try sql.execute("PRAGMA query_only = ON")
        let interval = try opening(db)
        #expect(interval.rowCount == 206)
        var resident = Array(keys.suffix(60))
        var start = keys.count - resident.count
        let initial = try #require(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: start))
        var plan = initial
        var previous: PassiveVisualHistoryOrdinaryNavigationReceipt?
        for expectedCount in [100, 140, 180, 206] {
            guard case .preceding(let receipt) = plan else {
                Issue.record("Missing exact continued predecessor")
                return
            }
            let prefix = Array(keys[(start - receipt.rowCount)..<start])
            #expect(receipt.rowCount <= 40 && receipt.predecessorIDs == prefix.map(\.id))
            #expect(receipt.matchesResidentSuffix(resident, windowStart: start))
            #expect(try db.authorizesPassiveVisualHistoryOrdinaryNavigation(interval: interval, receipt: receipt,
                currentResident: resident, currentWindowStart: start, preparedPrefix: prefix,
                preparedStart: start, preparedHasMore: start > prefix.count))
            resident = prefix + resident
            start -= prefix.count
            #expect(resident.count == expectedCount && resident == Array(keys.suffix(expectedCount)))
            try rejectContinuation(db, interval: interval, receipt: receipt, resident: resident, start: start)
            if let previous {
                #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: interval,
                    previousReceipt: previous, residentSuffix: resident, residentWindowStart: start) == nil)
            }
            previous = receipt
            plan = try #require(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: interval,
                previousReceipt: receipt, residentSuffix: resident, residentWindowStart: start))
        }
        guard case .complete(let firstLatest) = plan else {
            Issue.record("Full verified logical interval should be resident")
            return
        }
        #expect(firstLatest == 0 && resident == keys && start == 0)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        let last = try #require(previous)
        let reopened = try opening(db)
        #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: reopened,
            previousReceipt: last, residentSuffix: resident, residentWindowStart: start) == nil)
        try sql.execute("PRAGMA query_only = OFF")
        try sql.run("UPDATE messages SET content = 'changed' WHERE id = 'reply-49'")
        #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            previousReceipt: last, residentSuffix: resident, residentWindowStart: start) == nil)
    }

    private func rejectContinuation(_ db: DatabaseManager, interval: PassiveVisualHistoryInterval,
                                    receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
                                    resident: [PassiveVisualHistoryResidentKey], start: Int) throws {
        var wrongRole = resident
        wrongRole[0] = .init(id: resident[0].id, role: resident[0].role == "user" ? "assistant" : "user")
        for keys in [wrongRole, Array(resident.reversed()), Array(resident.dropLast())] {
            #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: interval,
                previousReceipt: receipt, residentSuffix: keys, residentWindowStart: start) == nil)
        }
        #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            previousReceipt: receipt, residentSuffix: resident, residentWindowStart: start + 1) == nil)
        #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: interval,
            previousReceipt: receipt, residentSuffix: resident, residentWindowStart: start, rowLimit: 41) == nil)
    }

    @Test("Fresh exceptional large-tail recovery rejects the stale epoch and proves every bounded key chunk")
    func recoverMetadataFrontier() throws {
        let (db, sql, keys) = try fixture(long: true, replyCount: 205)
        let oldInterval = try opening(db)
        let before = Array(keys.suffix(60))
        let initial = try #require(try db.preparePassiveVisualHistoryOrdinaryNavigation(interval: oldInterval,
            residentSuffix: before, residentWindowStart: 146))
        guard case .preceding(let first) = initial else {
            Issue.record("Missing first real persisted predecessor")
            return
        }
        let afterFirst = Array(keys.suffix(100))
        let continued = try #require(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: oldInterval,
            previousReceipt: first, residentSuffix: afterFirst, residentWindowStart: 106))
        guard case .preceding(let previous) = continued else {
            Issue.record("Missing second real persisted predecessor")
            return
        }
        let resident = Array(keys.suffix(140)), start = 66
        // Content changes do not change the identities but the old epoch must
        // no longer issue a page. Invalid UTF8 bodies prove no prose decoding.
        try sql.run("UPDATE messages SET content = CAST(X'ff' AS TEXT) WHERE id IN ('reply-200', 'reply-79')")
        #expect(try db.continuePassiveVisualHistoryOrdinaryNavigation(interval: oldInterval,
            previousReceipt: previous, residentSuffix: resident, residentWindowStart: start) == nil)
        #expect(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: oldInterval,
            residentSuffix: resident, residentWindowStart: start) == nil)
        try sql.execute("PRAGMA query_only = ON")
        let fresh = try opening(db)
        try rejectRecovery(db, interval: fresh, resident: resident, start: start)
        let plan = try #require(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: fresh,
            residentSuffix: resident, residentWindowStart: start))
        guard case .preceding(let restored) = plan else {
            Issue.record("Exact fresh large-tail recovery must issue one page")
            return
        }
        #expect(restored.rowCount == 40 && restored.predecessorIDs == Array(keys[26..<66]).map(\.id))
        let atCap = try #require(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: fresh,
            residentSuffix: Array(keys.suffix(130)), residentWindowStart: 76))
        guard case .preceding(let capReceipt) = atCap else {
            Issue.record("The exact former cap must be recoverable")
            return
        }
        #expect(capReceipt.rowCount == 40)
        let complete = try #require(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: fresh,
            residentSuffix: keys, residentWindowStart: 0))
        guard case .complete(let lower) = complete else {
            Issue.record("An exact complete large interval must remain a boundary fact")
            return
        }
        #expect(lower == 0)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Recovery of a large resident tail proves the exact latest-ten lower position inside its ordered chunks")
    func recoverCompleteBoundaryWithinOlderRows() throws {
        let (db, sql, latestKeys) = try fixture(long: false)
        let older = (0..<150).map { PassiveVisualHistoryResidentKey(id: "old-extra-\($0)", role: "assistant") }
        for row in older {
            try db.insertMessage(id: row.id, sessionId: "chat", role: row.role, content: "older saved answer")
        }
        try sql.run("UPDATE messages SET created_at = 41 WHERE id LIKE 'old-extra-%'")
        try sql.execute("PRAGMA query_only = ON")
        let interval = try opening(db)
        let keys = older + latestKeys, resident = Array(keys.suffix(140))
        #expect(interval.rowCount == 20 && resident.count == 140)
        let plan = try #require(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: keys.count - resident.count))
        guard case .complete(let lower) = plan else {
            Issue.record("Expected exact boundary within the already resident large tail")
            return
        }
        #expect(lower == 120 && resident[lower].id == "request-2")
    }

    private func rejectRecovery(_ db: DatabaseManager, interval: PassiveVisualHistoryInterval,
                                resident: [PassiveVisualHistoryResidentKey], start: Int) throws {
        var wrongRole = resident
        // A non-edge chunk must still match, not merely the first/last rows.
        wrongRole[43] = .init(id: resident[43].id, role: "user")
        var duplicate = resident
        duplicate[70] = duplicate[71]
        for keys in [wrongRole, duplicate, Array(resident.reversed())] {
            #expect(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: interval,
                residentSuffix: keys, residentWindowStart: start) == nil)
        }
        #expect(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: start + 1) == nil)
        #expect(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: Array(resident.suffix(129)), residentWindowStart: start + 11) == nil)
        #expect(try db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: interval,
            residentSuffix: resident, residentWindowStart: start, rowLimit: 41) == nil)
    }

    private func fixture(long: Bool, replyCount: Int = 110)
        throws -> (DatabaseManager, Connection, [PassiveVisualHistoryResidentKey]) {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        try #require(db.isInMemory)
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        try db.insertSession(id: "chat", projectId: "fixture", title: "Synthetic", directory: "/fixture")
        var keys: [PassiveVisualHistoryResidentKey] = []
        if long {
            try db.insertMessage(id: "request", sessionId: "chat", role: "user", content: "question")
            keys.append(.init(id: "request", role: "user"))
            for i in 0..<replyCount {
                let id = "reply-\(i)"
                try db.insertMessage(id: id, sessionId: "chat", role: "assistant", content: "answer")
                keys.append(.init(id: id, role: "assistant"))
            }
        } else {
            for i in 0..<12 {
                let request = "request-\(i)", reply = "reply-\(i)"
                try db.insertMessage(id: request, sessionId: "chat", role: "user", content: "question")
                try db.insertMessage(id: reply, sessionId: "chat", role: "assistant", content: "answer")
                keys.append(.init(id: request, role: "user"))
                keys.append(.init(id: reply, role: "assistant"))
            }
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        return (db, sql, keys)
    }

    private func opening(_ db: DatabaseManager) throws -> PassiveVisualHistoryInterval {
        let generation = try #require(db.startupReadReceipt)
        return try #require(try db.openPassiveVisualHistory(sessionID: "chat", projectRoot: "/fixture",
            sessionDirectory: "/fixture", expectedGeneration: generation))
    }
}
