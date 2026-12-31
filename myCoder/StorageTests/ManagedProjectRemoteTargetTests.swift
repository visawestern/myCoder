import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Lifecycle-bound passive project remote target CRUD")
struct ManagedProjectRemoteTargetTests {
    private let path = "/synthetic/remote-project"
    private let stable = "stable-remote-project"
    private let pin = Data(repeating: 8, count: 32)

    private func seed(_ db: DatabaseManager) throws -> ProjectRemoteTarget.Project {
        try db.insertProject(id: path, name: "Fixture", path: path, stableId: stable)
        return try #require(ProjectRemoteTarget.Project(stableID: stable, registeredRoot: path))
    }

    private func visit(_ db: DatabaseManager, project: ProjectRemoteTarget.Project) throws
        -> ProjectRemoteTargetRegistryVisit {
        let generation = try #require(db.startupReadReceipt)
        return try #require(try db.captureProjectRemoteTargetRegistry(project: project, expectedGeneration: generation))
    }

    private func endpoint() throws -> ProjectRemoteTarget.Endpoint {
        try #require(ProjectRemoteTarget.Endpoint(host: "target.example", login: "release", port: 22))
    }

    private func create(_ db: DatabaseManager, visit: ProjectRemoteTargetRegistryVisit) throws
        -> ManagedProjectRemoteTargetRecord {
        try db.createProjectRemoteTarget(visit: visit, endpoint: endpoint(), remoteRoot: "/srv/project", hostKeySHA256: pin)
    }

    @Test("Prepared manager captures exact owner and performs only passive CRUD; stale record is refused")
    func passiveCRUD() throws {
        let db = DatabaseManager.createInMemory()
        let project = try seed(db)
        let captured = try visit(db, project: project)
        let first = try create(db, visit: captured)
        #expect(try db.readProjectRemoteTarget(id: first.target.id, visit: captured) == first)
        let sql = try #require(db.db)
        let before = try ProjectRemoteTargetSchema.verifiedStamp(on: sql)
        try sql.run("UPDATE projects SET git_remote='irrelevant' WHERE id=?", path)
        #expect(try ProjectRemoteTargetSchema.verifiedStamp(on: sql) == before)
        let replacement = try db.replaceProjectRemoteTarget(first, endpoint: endpoint(),
                                                            remoteRoot: "/srv/new", hostKeySHA256: pin)
        #expect(replacement.target.revision == 2)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try db.revokeProjectRemoteTarget(first) }
        try db.revokeProjectRemoteTarget(replacement)
        #expect(try db.readProjectRemoteTarget(id: first.target.id, visit: captured) == nil)
    }

    @Test("Even exact row fields after A→B→A project rename cannot resurrect a captured editor")
    func ownerABA() throws {
        let db = DatabaseManager.createInMemory()
        let project = try seed(db)
        let captured = try visit(db, project: project)
        let first = try create(db, visit: captured)
        let sql = try #require(db.db)
        let rowID = try sql.scalar("SELECT rowid FROM projects WHERE id=?", path) as? Int64
        let created = try sql.scalar("SELECT created_at FROM projects WHERE id=?", path) as? Int64
        let before = try ProjectRemoteTargetSchema.verifiedStamp(on: sql)
        try sql.run("UPDATE projects SET id='/moved',path='/moved' WHERE id=?", path)
        try sql.run("UPDATE projects SET id=?,path=? WHERE id='/moved'", path, path)
        #expect(try sql.scalar("SELECT rowid FROM projects WHERE id=?", path) as? Int64 == rowID)
        #expect(try sql.scalar("SELECT created_at FROM projects WHERE id=?", path) as? Int64 == created)
        #expect(try ProjectRemoteTargetSchema.verifiedStamp(on: sql).ownerRevision == before.ownerRevision + 2)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try create(db, visit: captured) }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try db.readProjectRemoteTarget(id: first.target.id, visit: captured)
        }
        let renewed = try visit(db, project: project)
        #expect(try db.readProjectRemoteTarget(id: first.target.id, visit: renewed) == nil)
        #expect(try create(db, visit: renewed).target.id != first.target.id)
    }

    @Test("Reopening the same file or using another manager invalidates a captured prepared visit")
    func managerGeneration() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-manager")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let project = try seed(db)
        let oldGeneration = try #require(db.startupReadReceipt)
        let captured = try visit(db, project: project)
        let first = try create(db, visit: captured)
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt != oldGeneration)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try create(db, visit: captured) }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try db.revokeProjectRemoteTarget(first) }
        let renewed = try visit(db, project: project)
        #expect(try db.readProjectRemoteTarget(id: first.target.id, visit: renewed)?.target == first.target)
        let other = DatabaseManager(preparingAt: url)
        defer { other.disconnectForReset() }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try other.readProjectRemoteTarget(id: first.target.id, visit: renewed)
        }
    }

    @Test("Real prepared application database VACUUM keeps the passive registry and exact target")
    func vacuumPreservesRegistry() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-manager-vacuum")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager(preparingAt: scratch.appendingPathComponent("only-synthetic.sqlite"))
        defer { db.disconnectForReset() }
        let p = try seed(db)
        let first = try create(db, visit: visit(db, project: p))
        try db.insertProject(id: "/other", name: "Other", path: "/other", stableId: "other")
        let sql = try #require(db.db)
        try sql.run("DELETE FROM projects WHERE id='/other'")
        let before = try ProjectRemoteTargetSchema.verifiedStamp(on: sql)
        try db.vacuum()
        let after = try ProjectRemoteTargetSchema.verifiedStamp(on: sql)
        #expect(before == after)
        let current = try visit(db, project: p)
        #expect(try db.readProjectRemoteTarget(id: first.target.id, visit: current)?.target == first.target)
    }

    @Test("Same-handle explicit full reset creates a new epoch even if the original project is reseeded")
    func fullReset() throws {
        let db = DatabaseManager.createInMemory()
        let project = try seed(db)
        let captured = try visit(db, project: project)
        let first = try create(db, visit: captured)
        let oldEpoch = try ProjectRemoteTargetSchema.verify(on: try #require(db.db))
        let oldGeneration = try #require(db.startupReadReceipt)
        try db.reset()
        let newGeneration = try #require(db.startupReadReceipt)
        #expect(newGeneration != oldGeneration)
        #expect(try ProjectRemoteTargetSchema.verify(on: try #require(db.db)) != oldEpoch)
        _ = try seed(db)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try db.captureProjectRemoteTargetRegistry(project: project, expectedGeneration: oldGeneration)
        }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try create(db, visit: captured) }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try db.revokeProjectRemoteTarget(first) }
        let renewed = try visit(db, project: project)
        #expect(try db.readProjectRemoteTarget(id: first.target.id, visit: renewed) == nil)
        #expect(try create(db, visit: renewed).target.id != first.target.id)
    }
}
