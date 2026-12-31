import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Passive project remote target SQLite registry")
struct ProjectRemoteTargetStoreTests {
    private typealias Store = ProjectRemoteTargetStore
    private typealias Schema = ProjectRemoteTargetSchema
    private typealias Failure = ProjectRemoteTargetStoreError
    private typealias Target = ProjectRemoteTarget

    private let pin = Data(repeating: 7, count: 32)
    private let newPin = Data(repeating: 9, count: 32)
    private let root = "/workspace/café"
    private let stableID = "stable-1"

    private func seed(on db: Connection, install: Bool = true, uniquePaths: Bool = true,
                      indexedIDs: Bool = true, rowID: Int64 = 1) throws {
        let pathConstraint = uniquePaths ? "UNIQUE" : ""
        let idConstraint = indexedIDs ? "PRIMARY KEY" : ""
        try db.execute("""
            CREATE TABLE projects(id TEXT \(idConstraint),path TEXT \(pathConstraint),stable_id TEXT,created_at INTEGER,
              archived_at INTEGER,git_remote TEXT)
            """)
        try db.execute("PRAGMA recursive_triggers=OFF")
        try db.execute("PRAGMA foreign_keys=OFF")
        try addProject(rowID: rowID, path: root, stable: stableID, on: db)
        try db.run("UPDATE projects SET git_remote=? WHERE rowid=?", "ssh://unverified.example/project", rowID)
        if install { try Schema.ensure(on: db) }
    }

    private func addProject(rowID: Int64, path: String, stable: String, on db: Connection) throws {
        try db.run("INSERT INTO projects(rowid,id,path,stable_id,created_at) VALUES(?,?,?,?,100)",
            rowID, path, path, stable)
    }

    private func project(path: String? = nil, stable: String? = nil) throws -> Target.Project {
        try #require(Target.Project(stableID: stable ?? stableID, registeredRoot: path ?? root))
    }

    private func endpoint(host: String = "deploy.example", login: String = "release", port: Int = 22) throws
        -> Target.Endpoint {
        try #require(Target.Endpoint(host: host, login: login, port: port))
    }

    private func create(on db: Connection, project selected: Target.Project? = nil) throws -> ProjectRemoteTargetRecord {
        try Store.create(project: selected ?? project(), endpoint: endpoint(), remoteRoot: "/srv/café",
                         hostKeySHA256: pin, on: db)
    }

    private func tombstone(_ id: UUID, revision: Int64, on db: Connection) throws {
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT revision,state,project_created_at,project_stable_id,project_root,host,login,
              port,remote_root,host_key_sha256 FROM main.project_remote_target WHERE id=? COLLATE BINARY
            """, id.uuidString))
        let row = try #require(rows.first)
        #expect(rows.count == 1 && row.count == 10)
        #expect(row[0] as? Int64 == revision && row[1] as? String == "revoked")
        #expect(row.dropFirst(2).allSatisfy { $0 == nil })
    }

    @Test("No implicit schema creation or Git remote import, warm ensure is idempotent")
    func explicitInstallOnly() throws {
        let db = try Connection(.inMemory)
        try seed(on: db, install: false)
        let p = try project()
        #expect(throws: Failure.invalidSchema) {
            _ = try Store.read(id: UUID(), project: p, on: db)
        }
        #expect(throws: Failure.invalidSchema) {
            _ = try create(on: db)
        }
        #expect(try db.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'project_remote_target*'") as? Int64 == 0)
        try Schema.ensure(on: db)
        let epoch = try Schema.verify(on: db)
        let schemaCookie = try db.scalar("PRAGMA schema_version") as? Int64
        try Schema.ensure(on: db)
        #expect(try Schema.verify(on: db) == epoch)
        #expect(try db.scalar("PRAGMA schema_version") as? Int64 == schemaCookie)
        #expect(try db.scalar("SELECT COUNT(*) FROM main.project_remote_target") as? Int64 == 0)
        #expect(try db.scalar("SELECT git_remote FROM projects WHERE rowid=1") as? String == "ssh://unverified.example/project")
    }

    @Test("Exact metadata persists across reopen, replacement is one CAS revision")
    func roundTripAndReplacement() throws {
        let scratch = try TestDatabaseScratch.directory("passive-project-remote")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("synthetic.sqlite")
        let expected: ProjectRemoteTargetRecord
        let p = try project()
        do {
            let db = try Connection(url.path)
            try seed(on: db)
            let initial = try create(on: db)
            #expect(initial.target.revision == 1)
            #expect(try Store.read(id: initial.target.id, project: p, on: db) == initial)
            let selectedEndpoint = try endpoint(host: "other.example", login: "Release", port: 2222)
            expected = try Store.replace(initial, endpoint: selectedEndpoint, remoteRoot: "/srv/cafe\u{301}",
                                         hostKeySHA256: newPin, on: db)
            #expect(expected.target.id == initial.target.id && expected.target.revision == 2)
            #expect(expected.target.endpoint == selectedEndpoint && expected.target.hostKeySHA256 == newPin)
            #expect(expected.target.remoteRoot == Data("/srv/cafe\u{301}".utf8))
            let storedRoot = try #require(try db.scalar("SELECT remote_root FROM project_remote_target") as? Blob)
            #expect(Data(storedRoot.bytes) == expected.target.remoteRoot)
            #expect(throws: Failure.staleRecord) {
                _ = try Store.replace(initial, endpoint: selectedEndpoint, remoteRoot: "/srv/other",
                                      hostKeySHA256: pin, on: db)
            }
            #expect(throws: Failure.staleRecord) { try Store.revoke(initial, on: db) }
        }
        let reopened = try Connection(url.path)
        #expect(try Store.read(id: expected.target.id, project: p, on: reopened) == expected)
        #expect(try reopened.scalar("SELECT COUNT(*) FROM project_remote_target") as? Int64 == 1)
    }

    @Test("Only one exact non-archived registered project owns a record")
    func projectOwnership() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let original = try create(on: db)
        let alias = try project(path: "/workspace/cafe\u{301}")
        let different = try project(stable: "different")
        let foreign = try project(path: "/foreign", stable: "foreign")
        try addProject(rowID: 2, path: "/foreign", stable: "foreign", on: db)
        for p in [alias, different, foreign] {
            #expect(try Store.read(id: original.target.id, project: p, on: db) == nil)
        }
        for p in [alias, different] {
            #expect(throws: Failure.projectUnavailable) { _ = try create(on: db, project: p) }
        }
        try addProject(rowID: 3, path: "/duplicate", stable: stableID, on: db)
        #expect(try Store.read(id: original.target.id, project: try project(), on: db) == nil)
        #expect(throws: Failure.projectUnavailable) { _ = try create(on: db) }
        try db.run("DELETE FROM projects WHERE rowid=3")
        // Resolving registry ambiguity cannot resurrect the old target.
        try tombstone(original.target.id, revision: 2, on: db)
        #expect(try Store.read(id: original.target.id, project: try project(), on: db) == nil)
        let fresh = try create(on: db)
        #expect(fresh.target.id != original.target.id)
    }

    @Test("Ambiguous path claim refuses even with a different stable ID; disappearing claimant never revives")
    func duplicateRootClaim() throws {
        // Synthetic malformed registry without the normal unique-path constraint.
        let db = try Connection(.inMemory)
        try seed(on: db, install: false, uniquePaths: false)
        try addProject(rowID: 2, path: "/foreign", stable: "foreign", on: db)
        try db.run("UPDATE projects SET path=? WHERE rowid=2", root)
        try Schema.ensure(on: db)
        #expect(throws: Failure.projectUnavailable) { _ = try create(on: db) }
        try db.run("UPDATE projects SET path='/foreign' WHERE rowid=2")
        let original = try create(on: db)
        try db.run("UPDATE projects SET path=? WHERE rowid=2", root)
        try tombstone(original.target.id, revision: 2, on: db)
        #expect(throws: Failure.projectUnavailable) { _ = try create(on: db) }
        try db.run("UPDATE projects SET path='/foreign' WHERE rowid=2")
        #expect(try Store.read(id: original.target.id, project: try project(), on: db) == nil)
    }

    @Test("Explicit revoke scrubs metadata, protects nonreuse, and requires an exact live receipt")
    func revokeAndNonreuse() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let original = try create(on: db)
        let id = original.target.id
        try Store.revoke(original, on: db)
        try tombstone(id, revision: 2, on: db)
        #expect(try Store.read(id: id, project: try project(), on: db) == nil)
        #expect(throws: Failure.staleRecord) { try Store.revoke(original, on: db) }
        #expect(throws: Failure.staleRecord) {
            _ = try Store.replace(original, endpoint: endpoint(), remoteRoot: "/srv/other", hostKeySHA256: pin, on: db)
        }
        #expect(throws: (any Error).self) { try db.run("DELETE FROM project_remote_target WHERE id=?", id.uuidString) }
        #expect(throws: (any Error).self) {
            try db.run("INSERT OR REPLACE INTO project_remote_target(id,revision,state) VALUES(?,1,'revoked')", id.uuidString)
        }
        #expect(throws: (any Error).self) {
            try db.run("UPDATE project_remote_target SET revision=3 WHERE id=?", id.uuidString)
        }
        let newRecord = try create(on: db)
        #expect(newRecord.target.id != id && newRecord.target.revision == 1)
        try tombstone(id, revision: 2, on: db)
    }

    @Test("Ordinary project updates keep records; archive, rename, replacement and same-ID recreation never revive")
    func projectMutationFences() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let first = try create(on: db)
        let p = try project()
        try db.run("UPDATE projects SET git_remote='other' WHERE rowid=1")
        #expect(try Store.read(id: first.target.id, project: p, on: db) == first)
        try db.run("UPDATE projects SET archived_at=101 WHERE rowid=1")
        try tombstone(first.target.id, revision: 2, on: db)
        #expect(throws: Failure.projectUnavailable) { _ = try create(on: db) }
        try db.run("UPDATE projects SET archived_at=NULL WHERE rowid=1")
        #expect(try Store.read(id: first.target.id, project: p, on: db) == nil)
        let second = try create(on: db)
        try db.run("UPDATE projects SET path='/new',id='/new' WHERE rowid=1")
        try tombstone(second.target.id, revision: 2, on: db)
        let renamed = try project(path: "/new")
        let third = try create(on: db, project: renamed)
        try db.run("DELETE FROM projects WHERE rowid=1")
        try addProject(rowID: 1, path: "/new", stable: stableID, on: db)
        try tombstone(third.target.id, revision: 2, on: db)
        #expect(try Store.read(id: third.target.id, project: renamed, on: db) == nil)
        let fourth = try create(on: db, project: renamed)
        try db.run("INSERT OR REPLACE INTO projects(rowid,id,path,stable_id,created_at) VALUES(8,'/new','/new','new-stable',100)")
        try tombstone(fourth.target.id, revision: 2, on: db)
        #expect(throws: Failure.staleRecord) { try Store.revoke(fourth, on: db) }
    }

    @Test("Raw row changes cannot bypass revision or change owner bytes; malformed owned pins and endpoints refuse")
    func rawConstraints() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let original = try create(on: db)
        let id = original.target.id.uuidString
        #expect(throws: (any Error).self) {
            try db.run("UPDATE project_remote_target SET host='other.example' WHERE id=?", id)
        }
        #expect(throws: (any Error).self) {
            try db.run("UPDATE project_remote_target SET revision=2,project_root=? WHERE id=?",
                Blob(bytes: Array("/foreign".utf8)), id)
        }
        #expect(throws: (any Error).self) {
            try db.run("UPDATE project_remote_target SET revision=2,host_key_sha256=? WHERE id=?", Blob(bytes: [1]), id)
        }
        #expect(try Store.read(id: original.target.id, project: try project(), on: db) == original)
        // A valid SQLite scalar shape need not be a valid typed endpoint.
        try db.run("UPDATE project_remote_target SET revision=2,host='u@host' WHERE id=?", id)
        #expect(throws: Failure.invalidRecord) {
            _ = try Store.read(id: original.target.id, project: project(), on: db)
        }
    }

    @Test("Tampered or partial schema fails without healing; read-only lookup does not write")
    func schemaRefusalAndReadOnly() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let original = try create(on: db)
        let p = try project()
        let before = try db.scalar("PRAGMA schema_version") as? Int64
        try db.execute("PRAGMA query_only=ON")
        #expect(try Store.read(id: original.target.id, project: p, on: db) == original)
        #expect(try db.scalar("PRAGMA schema_version") as? Int64 == before)
        try db.execute("PRAGMA query_only=OFF")
        try db.execute("""
            CREATE TRIGGER synthetic_unexpected AFTER UPDATE ON project_remote_target
            BEGIN SELECT 1; END
            """)
        #expect(throws: Failure.invalidSchema) { try Schema.ensure(on: db) }
        #expect(throws: Failure.invalidSchema) { _ = try Store.read(id: original.target.id, project: p, on: db) }
        try db.execute("DROP TRIGGER synthetic_unexpected")
        #expect(try Store.read(id: original.target.id, project: p, on: db) == original)
        try db.execute("DROP TRIGGER project_remote_target_project_update")
        #expect(throws: Failure.invalidSchema) { try Schema.ensure(on: db) }
        // The failed ensure cannot strand a transaction or repair the schema.
        try db.transaction(.deferred) {
            let missingFence = try db.scalar("SELECT name FROM sqlite_schema WHERE name='project_remote_target_project_update'")
            let revision = try db.scalar("SELECT revision FROM project_remote_target") as? Int64
            #expect(missingFence == nil)
            #expect(revision == 1)
        }
    }

    @Test("Failed fresh registry DDL rolls back and releases its own savepoint without aborting a caller transaction")
    func failedInstallLeavesConnectionUsable() throws {
        let db = try Connection(.inMemory)
        // Missing legacy project owner column forces failure after registry
        // DDL starts. This fixture intentionally has no user data.
        try db.execute("CREATE TABLE projects(id TEXT PRIMARY KEY,path TEXT,created_at INTEGER,archived_at INTEGER)")
        #expect(throws: (any Error).self) { try Schema.ensure(on: db) }
        #expect(try db.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'project_remote_target*'") as? Int64 == 0)
        try db.transaction(.immediate) {
            #expect(throws: (any Error).self) { try Schema.ensure(on: db) }
            let remainingObjects = try db.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'project_remote_target*'") as? Int64
            #expect(remainingObjects == 0)
            // The caller's transaction still owns this later independent change.
            try db.run("INSERT INTO projects(id,path,created_at) VALUES('/synthetic','/synthetic',1)")
        }
        #expect(try db.scalar("SELECT COUNT(*) FROM projects") as? Int64 == 1)
        try db.execute("ALTER TABLE projects ADD COLUMN stable_id TEXT")
        try Schema.ensure(on: db)
        _ = try Schema.verify(on: db)
        #expect(try db.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'project_remote_target*'") as? Int64 == 9)
        #expect(try db.scalar("SELECT COUNT(*) FROM project_remote_target") as? Int64 == 0)
    }

    @Test("Explicit synthetic full reset changes epoch; stale receipts remain unusable")
    func resetEpoch() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let original = try create(on: db)
        let epoch = try Schema.verify(on: db)
        try Schema.dropForExplicitReset(on: db)
        try Schema.ensure(on: db)
        #expect(try Schema.verify(on: db) != epoch)
        #expect(try db.scalar("SELECT COUNT(*) FROM project_remote_target") as? Int64 == 0)
        let newRecord = try create(on: db)
        #expect(newRecord.target.id != original.target.id)
        #expect(throws: Failure.staleRecord) { try Store.revoke(original, on: db) }
        #expect(try Store.read(id: newRecord.target.id, project: try project(), on: db) == newRecord)
    }

    @Test("Real VACUUM renumbering preserves stored target and denies a captured physical owner visit")
    func vacuumRenumbering() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-vacuum-rowid")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = try Connection(scratch.appendingPathComponent("synthetic.sqlite").path)
        // Deliberately index-free synthetic projects table guarantees that this
        // VACUUM may change implicit rowid. No real project DB is involved.
        try seed(on: db, uniquePaths: false, indexedIDs: false, rowID: 42)
        let original = try create(on: db)
        let p = try project()
        let old = try #require(try Store.captureOwner(project: p, on: db))
        let before = try db.scalar("SELECT rowid FROM projects WHERE path=?", root) as? Int64
        try db.execute("VACUUM")
        let after = try db.scalar("SELECT rowid FROM projects WHERE path=?", root) as? Int64
        #expect(before == 42 && after == 1)
        #expect(throws: Failure.staleRecord) {
            _ = try Store.read(id: original.target.id, project: p, expectedOwner: old, on: db)
        }
        #expect(throws: Failure.staleRecord) {
            _ = try Store.create(project: p, endpoint: endpoint(), remoteRoot: "/srv/other",
                                 hostKeySHA256: pin, expectedOwner: old, on: db)
        }
        // Fresh exact logical owner can reopen the same target, despite rowid change.
        let current = try #require(try Store.captureOwner(project: p, on: db))
        let reopened = try #require(try Store.read(id: original.target.id, project: p, expectedOwner: current, on: db))
        #expect(reopened.target == original.target)
        #expect(throws: Failure.staleRecord) { try Store.revoke(original, on: db) }
        // Reusing the old physical rowid for an unrelated project must not revoke our record.
        try addProject(rowID: 42, path: "/unrelated", stable: "unrelated", on: db)
        try db.run("DELETE FROM projects WHERE rowid=42")
        #expect(try Store.read(id: original.target.id, project: p, on: db)?.target == original.target)
        try db.run("DELETE FROM projects WHERE path=?", root)
        try tombstone(original.target.id, revision: 2, on: db)
    }

    @Test("Terminal revision can revoke without overflow but cannot replace")
    func terminalRevision() throws {
        let db = try Connection(.inMemory)
        try seed(on: db)
        let p = try project()
        let id = UUID()
        try db.run("""
            INSERT INTO project_remote_target(id,revision,state,project_created_at,project_stable_id,
              project_root,host,login,port,remote_root,host_key_sha256)
            VALUES(?,9223372036854775807,'recorded',100,?,?,'deploy.example','release',22,?,?)
            """, id.uuidString, Blob(bytes: Array(p.stableID)), Blob(bytes: Array(p.registeredRoot)),
            Blob(bytes: Array("/srv/test".utf8)), Blob(bytes: Array(pin)))
        let expected = try #require(try Store.read(id: id, project: p, on: db))
        #expect(expected.target.revision == UInt64(Int64.max))
        #expect(throws: Failure.invalidTarget) {
            _ = try Store.replace(expected, endpoint: endpoint(), remoteRoot: "/srv/new", hostKeySHA256: newPin, on: db)
        }
        try Store.revoke(expected, on: db)
        try tombstone(id, revision: Int64.max, on: db)
    }
}
