import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage

@Suite("Task metadata relevance honors the current visible shelf", .serialized)
struct VersionedSkillTaskRelevanceShelfTests {
    private let phrase = "Swift actor cancellation"

    @Test("Hide highest-ranked exact guide before top-K; restoring cannot revive its old receipt")
    func hiddenReplacedBeforeLimitAndRevokedReceipt() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        for id in ["synthetic-a", "synthetic-b", "synthetic-c"] { _ = try add(db, generation, id: id) }
        let sql = try #require(db.db)
        let allQuery = try browsing(.all)
        let immutable = try #require(try db.searchVersionedSkills(allQuery, expectedGeneration: generation))
        let broad = try task(limit: 3)
        let narrow = try task(limit: 1)
        let full = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(broad, expectedGeneration: generation)) }
        #expect(full.hits.count == 3)
        let top = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(narrow, expectedGeneration: generation)) }
        let topHit = try #require(top.hits.first)
        let second = try #require(full.hits.dropFirst().first)
        #expect(topHit.editionID == full.hits.first?.editionID && top.hasMore)
        #expect(try db.isVersionedSkillTaskRelevanceCurrent(top))
        try visibility(db, generation, hitID: topHit.editionID, hidden: true)
        let after = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(narrow, expectedGeneration: generation)) }
        #expect(after.hits.map(\.editionID) == [second.editionID] && after.hasMore)
        #expect(after.catalogRevision == top.catalogRevision && after.shelfSnapshot != top.shelfSnapshot)
        #expect(try readOnly(sql) { try db.isVersionedSkillTaskRelevanceCurrent(top) } == false)
        #expect(try readOnly(sql) { try db.searchVersionedSkillsForTask(narrow, expectedGeneration: generation,
            expectedShelf: top.shelfSnapshot) } == nil)
        #expect(try readOnly(sql) { try db.isVersionedSkillTaskRelevanceCurrent(after) })
        try visibility(db, generation, hitID: topHit.editionID, hidden: false)
        let restored = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(narrow, expectedGeneration: generation)) }
        #expect(restored.hits.map(\.editionID) == [topHit.editionID])
        #expect(restored.shelfSnapshot != top.shelfSnapshot && restored.shelfSnapshot != after.shelfSnapshot)
        #expect(try db.isVersionedSkillTaskRelevanceCurrent(top) == false)
        #expect(try db.isVersionedSkillTaskRelevanceCurrent(after) == false)
        #expect(try db.isVersionedSkillTaskRelevanceCurrent(restored))
        // Immutable catalog identity, content digest, source/version, and catalog revision never change.
        #expect(try db.searchVersionedSkills(allQuery, expectedGeneration: generation) == immutable)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 3)
    }

    @Test("Hidden identity is byte-exact; foreign generation and a new catalog revision revoke receipts")
    func binaryIdentityAndCatalogRevision() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let first = try add(db, generation, id: "synthetic-é")
        let second = try add(db, generation, id: "synthetic-e\u{301}")
        let sql = try #require(db.db)
        let query = try task(limit: 3)
        let before = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(query, expectedGeneration: generation)) }
        #expect(Set(before.hits.map(\.editionID)) == [first.editionID, second.editionID])
        try visibility(db, generation, hitID: first.editionID, hidden: true)
        let after = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(query, expectedGeneration: generation)) }
        #expect(after.hits.map(\.editionID) == [second.editionID])
        #expect(after.hits.first?.guideID.utf8.elementsEqual("synthetic-e\u{301}".utf8) == true)
        #expect(!after.hasMore)
        let other = DatabaseManager.createInMemory()
        let foreign = try #require(other.startupReadReceipt)
        #expect(try other.isVersionedSkillTaskRelevanceCurrent(after) == false)
        #expect(try db.searchVersionedSkillsForTask(query, expectedGeneration: foreign) == nil)
        _ = try add(db, generation, id: "synthetic-new")
        #expect(try db.isVersionedSkillTaskRelevanceCurrent(after) == false)
        let latest = try readOnly(sql) { try #require(try db.searchVersionedSkillsForTask(query, expectedGeneration: generation,
            expectedShelf: after.shelfSnapshot)) }
        #expect(latest.catalogRevision != after.catalogRevision && latest.shelfSnapshot == after.shelfSnapshot)
        #expect(!latest.hits.contains { $0.editionID == first.editionID })
    }

    @Test("A damaged shelf state is unavailable, never an unfiltered catalog browse")
    func missingShelfFailClosed() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        _ = try add(db, generation, id: "synthetic-a")
        let sql = try #require(db.db)
        let query = try task(limit: 1)
        let before = try #require(try db.searchVersionedSkillsForTask(query, expectedGeneration: generation))
        try sql.run("DELETE FROM main.versioned_skill_shelf_state WHERE id=1") // synthetic corruption, never production.
        #expect(try readOnly(sql) { try db.searchVersionedSkillsForTask(query, expectedGeneration: generation) } == nil)
        #expect(try readOnly(sql) { try db.isVersionedSkillTaskRelevanceCurrent(before) } == false)
    }

    private func task(limit: Int) throws -> VersionedSkillTaskRelevanceQuery {
        try #require(VersionedSkillTaskRelevanceQuery(taskText: phrase, stack: "swift", limit: limit))
    }

    private func browsing(_ shelf: VersionedSkillSearchQuery.ShelfVisibility) throws -> VersionedSkillSearchQuery {
        try #require(VersionedSkillSearchQuery(text: "", shelfVisibility: shelf, limit: 8))
    }

    private func add(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                     id: String) throws -> VersionedSkillImportReceipt {
        let text = Data("Synthetic exact reviewed body \(id)".utf8)
        let proposal = VersionedSkillImportEdition(guideID: id, versionLabel: "v1", sourceOrigin: "synthetic",
            sourceLocator: "local:" + id, sourceRevision: "rev-v1", licenseID: "MIT", licenseNotice: "Synthetic only",
            name: "Swift actor cancellation", summary: "Actor cancellation and ownership", category: "synthetic",
            tags: ["actor", "cancellation"], stack: ["swift"], declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: text, expectedSHA256: VersionedSkillCatalogIdentity.digest(text)), head: .ifAbsent)
        return try #require(try db.importReviewedSkillEditions([proposal], expectedGeneration: generation).first)
    }

    private func visibility(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                            hitID: Int64, hidden: Bool) throws {
        let query = try browsing(hidden ? .visible : .hidden)
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        let hit = try #require(page.hits.first { $0.editionID == hitID })
        try db.setVersionedSkillHiddenInShelf(hidden, selected: hit, page: page)
    }

    /// Test-only read gate: actually deny catalog body, license, unrelated reads and all writes.
    private func readOnly<T>(_ sql: Connection, _ operation: () throws -> T) throws -> T {
        try sql.execute("PRAGMA query_only=ON")
        let status = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table), field = column.map { String(cString: $0) }
            if (name == "versioned_skill_body" && field == "markdown_utf8")
                || (name == "versioned_skill_edition" && field == "license_notice")
                || ["messages", "message_parts", "sessions", "projects", "personal_skill_note",
                    "versioned_skill_reference_note", "versioned_skill_reference_head", "versioned_skill_verification"].contains(name) {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer {
            _ = sqlite3_set_authorizer(sql.handle, nil, nil)
            try? sql.execute("PRAGMA query_only=OFF") // synthetic teardown only.
        }
        let value = try operation()
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        return value
    }
}
