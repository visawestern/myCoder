import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

/// Only synthetic, offline guides and explicit scratch SQLite connections.
@Suite("Persistent versioned skill catalog schema", .serialized)
struct VersionedSkillCatalogSchemaTests {
    private let stamp = 1_704_067_200.125

    @Test("The current schema persists v11 editions and only current metadata in its FTS index")
    func persistentEditions() throws {
        let scratch = try TestDatabaseScratch.directory("versioned-skill-schema")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("catalog.sqlite"))
        let initialGeneration = try #require(manager.startupReadReceipt)
        let oldBody = Data("# Synthetic first edition\nPrivate fixture body marker".utf8)
        let newBody = Data("# Synthetic next edition\nAnother body marker".utf8)
        let oldHash = VersionedSkillCatalogIdentity.digest(oldBody)
        let newHash = VersionedSkillCatalogIdentity.digest(newBody)
        do {
            let db = try #require(manager.db)
            #expect(try scalar(db, "SELECT MAX(version) FROM schema_version") == Int64(DatabaseManager.schemaVersion))
            try insertGuide(db, "guide")
            try insertBody(db, oldBody)
            try insertBody(db, newBody)
            try insertEdition(db, id: 11, guide: "guide", version: "v1", locator: "guide.md",
                              revision: "revision-a", title: "Firstfixture", digest: oldHash)
            try insertEdition(db, id: 12, guide: "guide", version: "v2", locator: "guide.md",
                              revision: "revision-b", title: "Nextfixture", digest: newHash)
            #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == 2)
            try db.run("INSERT INTO versioned_skill_head(guide_id, edition_id) VALUES (?, ?)", "guide", 11)
            #expect(try search(db, "Firstfixture") == [11])
            #expect(try search(db, "Nextfixture").isEmpty)
            #expect(try search(db, "Private").isEmpty)
            try db.run("UPDATE versioned_skill_head SET edition_id = 11 WHERE guide_id = 'guide'")
            #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == 3)
            try db.run("UPDATE versioned_skill_head SET edition_id = 12 WHERE guide_id = 'guide'")
            #expect(try search(db, "Firstfixture").isEmpty)
            #expect(try search(db, "Nextfixture") == [12])
            #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == 4)
            try insertVerification(db, id: 12, digest: newHash)
            #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == 5)
            let before = db.totalChanges
            try VersionedSkillCatalogSchema.ensure(on: db)
            #expect(db.totalChanges == before)
        }
        manager.disconnectForReset()
        manager.reopenAfterReset()
        let reopenedGeneration = try #require(manager.startupReadReceipt)
        #expect(initialGeneration != reopenedGeneration)
        let reopened = try #require(manager.db)
        try reopened.execute("PRAGMA query_only = ON")
        let before = reopened.totalChanges
        try VersionedSkillCatalogSchema.verify(on: reopened)
        #expect(try search(reopened, "Nextfixture") == [12])
        #expect(try scalar(reopened, "SELECT COUNT(*) FROM versioned_skill_edition") == 2)
        #expect(try scalar(reopened, "SELECT COUNT(*) FROM versioned_skill_body") == 2)
        #expect(try scalar(reopened, "SELECT COUNT(*) FROM versioned_skill_verification") == 1)
        #expect(try scalar(reopened, "SELECT revision FROM versioned_skill_catalog_revision") == 5)
        let body = try #require(try reopened.scalar(
            "SELECT markdown_utf8 FROM versioned_skill_body WHERE body_sha256 = ?", oldHash) as? Blob)
        #expect(Data(body.bytes) == oldBody)
        #expect(reopened.totalChanges == before)
        manager.disconnectForReset()
    }

    @Test("Explicit v10 scratch migration preserves old messages and settings and creates a pre-v11 backup")
    func migrateV10() throws {
        let scratch = try TestDatabaseScratch.directory("versioned-skill-migration")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("migration.sqlite")
        let manager = DatabaseManager(preparingAt: url)
        var previousLayout: InterfaceLayoutPreferences?
        do {
            let db = try #require(manager.db)
            try manager.insertProject(id: "fixture", name: "Project", path: "/synthetic-guide-migration")
            try manager.insertSession(id: "chat", projectId: "fixture", title: "Chat", directory: "/synthetic-guide-migration")
            try manager.insertMessage(id: "message", sessionId: "chat", role: "user", content: "Saved pre-migration")
            _ = try manager.loadOrInitializeInterfaceLayout()
            previousLayout = try manager.updateInterfaceLayout(.sidebar, width: 305)
            try VersionedSkillReferenceSchema.dropForExplicitReset(on: db)
            try VersionedSkillCatalogSchema.dropForExplicitReset(on: db)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: db)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: db)
            try db.run("DELETE FROM schema_version WHERE version > 10")
            try db.run("INSERT INTO schema_version(version, migrated_at) VALUES (10, 1704067200)")
        }
        manager.disconnectForReset()
        manager.reopenAfterReset()
        try #require(manager.startupReadReceipt != nil)
        let db = try #require(manager.db)
        let saved = try db.scalar("SELECT content FROM messages WHERE id = 'message'") as? String
        #expect(saved == "Saved pre-migration")
        #expect(try manager.readInterfaceLayoutIfPresent() == previousLayout)
        #expect(try scalar(db, "SELECT MAX(version) FROM schema_version") == Int64(DatabaseManager.schemaVersion))
        #expect(try scalar(db, "SELECT COUNT(*) FROM versioned_skill_edition") == 0)
        #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == 0)
        let backupURL = url.appendingPathExtension("pre-v11-backup")
        try #require(FileManager.default.fileExists(atPath: backupURL.path))
        let backup = try Connection(backupURL.path, readonly: true)
        #expect(try scalar(backup, "SELECT MAX(version) FROM schema_version") == 10)
        #expect(try backup.scalar("SELECT content FROM messages WHERE id = 'message'") as? String == saved)
        #expect(try backup.scalar("SELECT 1 FROM sqlite_schema WHERE name = 'versioned_skill_guide'") == nil)
        manager.disconnectForReset()
    }

    @Test("A late DDL conflict rolls back the whole new catalog, preserving unrelated schema")
    func atomicSchemaFailure() throws {
        let db = try Connection(.inMemory)
        try db.execute("""
            CREATE TABLE untouched (value INTEGER);
            INSERT INTO untouched VALUES (42);
            CREATE TRIGGER versioned_skill_head_ai AFTER INSERT ON untouched BEGIN SELECT 1; END;
            """)
        #expect(throws: (any Error).self) { try VersionedSkillCatalogSchema.ensure(on: db) }
        #expect(try scalar(db, "SELECT value FROM untouched") == 42)
        #expect(try scalar(db, "SELECT COUNT(*) FROM sqlite_schema WHERE type = 'table' AND name LIKE 'versioned_skill_%'") == 0)
        #expect(try db.scalar("SELECT tbl_name FROM sqlite_schema WHERE name = 'versioned_skill_head_ai'") as? String == "untouched")
        try db.execute("DROP TRIGGER versioned_skill_head_ai")
        try VersionedSkillCatalogSchema.ensure(on: db)
        #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == 0)
    }

    @Test("A normal table cannot impersonate a missing FTS structure")
    func rejectIncompleteSchema() throws {
        let db = try Connection(.inMemory)
        try db.execute("CREATE TABLE versioned_skill_search(name TEXT, summary TEXT, tags TEXT, stack TEXT)")
        #expect(throws: VersionedSkillCatalogSchema.Failure.incompleteExistingCatalog) {
            try VersionedSkillCatalogSchema.ensure(on: db)
        }
        #expect(try scalar(db, "SELECT COUNT(*) FROM sqlite_schema WHERE type = 'table' AND name LIKE 'versioned_skill_%'") == 1)
        #expect(try db.scalar("SELECT type FROM pragma_table_list('versioned_skill_search') WHERE name = 'versioned_skill_search'") as? String == "table")
    }

    @Test("Exact guide/body/source ownership, unknown facts and immutable history are enforced")
    func schemaOwnership() throws {
        let db = try Connection(.inMemory)
        try db.execute("PRAGMA foreign_keys = OFF")
        try VersionedSkillCatalogSchema.ensure(on: db)
        let a = "guide-e\u{0301}", b = "guide-\u{00E9}"
        #expect(a == b && !a.utf8.elementsEqual(b.utf8))
        try insertGuide(db, a)
        try insertGuide(db, b)
        let bodyA = Data("Unique synthetic A".utf8), bodyB = Data("Unique synthetic B".utf8)
        let hashA = VersionedSkillCatalogIdentity.digest(bodyA), hashB = VersionedSkillCatalogIdentity.digest(bodyB)
        try insertBody(db, bodyA)
        try insertBody(db, bodyB)
        try insertEdition(db, id: 1, guide: a, version: "one", locator: "a.md", revision: "one", title: "Guide A", digest: hashA)
        try insertEdition(db, id: 2, guide: b, version: "one", locator: "b.md", revision: "one", title: "Guide B", digest: hashB)
        try insertEdition(db, id: 3, guide: b, version: "reference", locator: "reference.md", revision: "reference",
                          title: "Reference", digest: nil)
        #expect(try scalar(db, "SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NULL AND license_id IS NULL AND stack IS NULL") == 1)
        try db.run("INSERT INTO versioned_skill_head(guide_id, edition_id) VALUES (?, ?)", a, 1)
        let revision = try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision")
        #expect(throws: (any Error).self) {
            try db.run("UPDATE versioned_skill_head SET edition_id = 2 WHERE guide_id = ?", a)
        }
        #expect(throws: (any Error).self) {
            try insertVerification(db, id: 2, digest: hashA)
        }
        #expect(throws: (any Error).self) {
            try insertVerification(db, id: 3, digest: hashA)
        }
        #expect(throws: (any Error).self) {
            try db.run("UPDATE versioned_skill_edition SET summary = 'overwritten' WHERE edition_id = 1")
        }
        #expect(throws: (any Error).self) {
            try db.run("DELETE FROM versioned_skill_body WHERE body_sha256 = ?", hashA)
        }
        #expect(throws: (any Error).self) {
            try db.run("INSERT OR REPLACE INTO versioned_skill_guide(guide_id, created_at) VALUES (?, ?)", a, stamp + 1)
        }
        #expect(throws: (any Error).self) {
            try insertEdition(db, id: 4, guide: b, version: "other", locator: "a.md", revision: "one", title: "Duplicate source", digest: hashB)
        }
        #expect(throws: (any Error).self) {
            try insertEdition(db, id: 4, guide: a, version: "one", locator: "different.md", revision: "new",
                              title: "Duplicate version", digest: hashB)
        }
        #expect(try scalar(db, "SELECT revision FROM versioned_skill_catalog_revision") == revision)
        #expect(try scalar(db, "SELECT edition_id FROM versioned_skill_head") == 1)
        #expect(try scalar(db, "SELECT COUNT(*) FROM versioned_skill_edition") == 3)
    }

    @Test("Inert catalog identifiers, digest and metadata arrays preserve genuine UTF-8 distinctions")
    func typedIdentityBounds() throws {
        let name = "e\u{0301}", alias = "\u{00E9}"
        #expect(name == alias && !name.utf8.elementsEqual(alias.utf8))
        #expect(VersionedSkillCatalogIdentity.validIdentifier(name))
        #expect(!VersionedSkillCatalogIdentity.validIdentifier(" padded "))
        #expect(!VersionedSkillCatalogIdentity.validIdentifier("bad\u{0000}suffix"))
        #expect(!VersionedSkillCatalogIdentity.validIdentifier(String(repeating: "é", count: 513)))
        let encoded = try #require(VersionedSkillCatalogIdentity.encodedMetadata([name, alias], maxBytes: 64))
        let decoded = try #require(VersionedSkillCatalogIdentity.decodedMetadata(encoded, maxBytes: 64))
        #expect(decoded.map { Data($0.utf8) } == [Data(name.utf8), Data(alias.utf8)])
        #expect(VersionedSkillCatalogIdentity.encodedMetadata([name, name], maxBytes: 64) == nil)
        #expect(VersionedSkillCatalogIdentity.decodedMetadata("[1]", maxBytes: 64) == nil)
        #expect(VersionedSkillCatalogIdentity.validBody(Data("# Markdown\nbody".utf8)))
        #expect(!VersionedSkillCatalogIdentity.validBody(Data([0xff, 0xfe])))
        #expect(!VersionedSkillCatalogIdentity.validBody(Data("   ".utf8)))
        #expect(!VersionedSkillCatalogIdentity.validBody(Data(repeating: 65, count: VersionedSkillCatalogLimits.bodyBytes + 1)))
        let digest = VersionedSkillCatalogIdentity.digest(Data("abc".utf8))
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(VersionedSkillCatalogIdentity.validDigest(digest))
        #expect(!VersionedSkillCatalogIdentity.validDigest(digest.uppercased()))
        #expect(VersionedSkillCatalogIdentity.validText("License\nnotice", maxBytes: 64))
    }

    private func scalar(_ db: Connection, _ sql: String) throws -> Int64? {
        try db.scalar(sql) as? Int64
    }

    private func search(_ db: Connection, _ term: String) throws -> [Int64] {
        try SQLiteSafeQuery.rows(db.prepare("SELECT rowid FROM versioned_skill_search WHERE versioned_skill_search MATCH ? ORDER BY rowid", term))
            .compactMap { $0[0] as? Int64 }
    }

    private func insertGuide(_ db: Connection, _ id: String) throws {
        try db.run("INSERT INTO versioned_skill_guide(guide_id, created_at) VALUES (?, ?)", id, stamp)
    }

    private func insertBody(_ db: Connection, _ body: Data) throws {
        try db.run("INSERT INTO versioned_skill_body(body_sha256, markdown_utf8, byte_count) VALUES (?, ?, ?)",
                   [VersionedSkillCatalogIdentity.digest(body), Blob(bytes: Array(body)), Int64(body.count)])
    }

    private func insertEdition(_ db: Connection, id: Int64, guide: String, version: String, locator: String,
                               revision: String, title: String, digest: String?) throws {
        try db.run("""
            INSERT INTO versioned_skill_edition(edition_id, guide_id, version_label, source_origin, source_locator,
              source_revision, license_id, license_notice, author_declared, name, summary, category, tags, stack,
              declared_requirements, body_sha256, imported_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [id, guide, version, "synthetic-offline-source", locator, revision,
                   digest == nil ? nil : "TEST", digest == nil ? nil : "Synthetic fixture permission only", nil,
                   title, "Synthetic metadata", "fixture", "[]", nil, nil, digest, stamp])
    }

    private func insertVerification(_ db: Connection, id: Int64, digest: String) throws {
        try db.run("""
            INSERT INTO versioned_skill_verification(edition_id, body_sha256, check_kind, environment,
               outcome, observed_at, detail) VALUES (?, ?, ?, ?, ?, ?, ?)
            """, [id, digest, "synthetic-fixture", "SQLite scratch", "inconclusive", stamp, "Fixture only"])
    }
}
