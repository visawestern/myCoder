import Foundation
import Testing
import SQLite
import SQLite3
@testable import MyCoderStorage

@Suite("Complete approved reference inventory and isolated import/replay", .serialized)
struct VersionedReviewedReferencePackInventoryTests {
    @Test("All initial approved packs plus seed persist exactly 2051 guides and 2052 editions in isolation")
    func actualCompleteInitialPackSet() throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let initialIDs = (1...55).map { String(format: "reviewed-reference-pack-%03d", $0) }
        let initial = inventory.descriptors.filter { initialIDs.contains($0.id) }
        #expect(initial.map(\.id) == initialIDs)
        #expect(initial.map(\.editionCount) == [7, 32, 45, 17, 14, 6, 10, 11, 37, 7, 38, 8, 31, 24, 43, 45, 38, 47, 40, 5, 32, 46, 38, 40, 22, 18, 37, 28, 40, 46, 30, 34, 39, 45, 40, 34, 35, 28, 46, 45, 35, 38, 40, 35, 42, 35, 35, 38, 36, 35, 34, 128, 128, 128, 28])
        #expect(inventory.editionCount == 2052 && inventory.logicalGuideCount == 2051)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let seedReceipts = try db.importReviewedSkillEditions(seed, expectedGeneration: generation)
        #expect(seedReceipts.count == 9 && seedReceipts.filter(\.headChanged).count == 8)
        for descriptor in initial {
            let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: descriptor.id)
            let receipts = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
            #expect(receipts.count == descriptor.editionCount)
            #expect(receipts.allSatisfy { $0.disposition == .inserted && $0.headChanged && $0.selectedAsCurrent })
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 2051)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 2052)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 2052)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 2051)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        let revision = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64)
        for descriptor in initial {
            let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: descriptor.id)
            let receipts = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
            #expect(receipts.count == descriptor.editionCount)
            #expect(receipts.allSatisfy { $0.disposition == .alreadyPresent && !$0.headChanged })
        }
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64 == revision)
        try exerciseRealCatalog(db, sql: sql, generation: generation)
    }

    private func exerciseRealCatalog(_ db: DatabaseManager, sql: Connection,
                                     generation: DatabaseStartupReadReceipt) throws {
        let pages = try #require(try sql.scalar("PRAGMA page_count") as? Int64)
        let size = try #require(try sql.scalar("PRAGMA page_size") as? Int64)
        try sql.execute("PRAGMA query_only = ON")
        let status = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table, let column else { return SQLITE_OK }
            let tableName = String(cString: table)
            let field = String(cString: column)
            if tableName == "versioned_skill_body" && !["body_sha256", "byte_count"].contains(field) { return SQLITE_DENY }
            if ["sessions", "messages", "message_parts", "projects"].contains(tableName)
                || field == "license_notice" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        var times: [Double] = []
        var maxVisibleBytes = 0
        for (term, stack) in [("lodas", "Lodash"), ("strings", "Go"), ("jinja", "Python"),
                              ("делегирование", "Планирование"), ("SwiftUI", nil), ("SQL", nil)] {
            let query = try #require(VersionedSkillSearchQuery(text: term, stack: stack, evidence: .missing, matchLastPrefix: true, limit: 8))
            let plan = try #require(DatabaseManager.versionedSkillSearchStatement(query: query, cursor: nil))
            let steps = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + plan.sql, plan.bindings))
            let descriptions = steps.compactMap { $0.last as? String }
            #expect(descriptions.contains { $0.contains("VIRTUAL TABLE INDEX") })
            #expect(descriptions.contains { $0.contains("versioned_skill_verification_edition") })
            let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
            #expect(!page.hits.isEmpty && page.hits.count <= 8, "No current result for \(term)")
            #expect(page.hits.allSatisfy { $0.isCurrent && (stack == nil || $0.stack?.contains(stack ?? "") == true) })
            let visibleBytes = page.hits.reduce(0) { $0 + $1.name.utf8.count + $1.summary.utf8.count }
            maxVisibleBytes = max(maxVisibleBytes, visibleBytes)
            for _ in 0..<15 {
                let start = ProcessInfo.processInfo.systemUptime
                let next = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
                times.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
                #expect(next.hits == page.hits)
            }
        }
        times.sort()
        print("C01 catalog bytes \(pages * size), max title+summary bytes \(maxVisibleBytes), \(times.count) reads p50 \(times[45]) p95 \(times[85]) ms")
        for query in [VersionedSkillSearchQuery(text: "SwiftUI", evidence: .passed),
                      VersionedSkillSearchQuery(text: "SwiftUI", versionLabel: "absent"),
                      VersionedSkillSearchQuery(text: "notincatalogzzzz")] {
            let filter = try #require(query)
            let result = try #require(try db.searchVersionedSkills(filter, expectedGeneration: generation))
            #expect(result.hits.isEmpty)
        }
    }
}
