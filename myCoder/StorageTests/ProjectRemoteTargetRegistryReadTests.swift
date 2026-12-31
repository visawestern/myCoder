import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Bounded passive remote target registry discovery")
struct ProjectRemoteTargetRegistryReadTests {
    private typealias Failure = ProjectRemoteTargetRegistryFailure
    private let ownRoot = "/synthetic/café"
    private let ownStable = "actual-stable-not-the-path"
    private let foreignRoot = "/synthetic/foreign"
    private let pin = Data(repeating: 3, count: 32)

    private func seed(_ db: DatabaseManager, root: String, stable: String) throws {
        try db.insertProject(id: root, name: "Synthetic", path: root, stableId: stable)
    }

    private func capture(_ db: DatabaseManager, root: String) throws -> ProjectRemoteTargetRegistryVisit {
        let generation = try #require(db.startupReadReceipt)
        return try #require(try db.captureProjectRemoteTargetRegistry(registeredRoot: root,
                                                                      expectedGeneration: generation))
    }

    private func endpoint() throws -> ProjectRemoteTarget.Endpoint {
        try #require(ProjectRemoteTarget.Endpoint(host: "synthetic.example", login: "fixture", port: 22))
    }

    private func create(_ db: DatabaseManager, visit: ProjectRemoteTargetRegistryVisit,
                        remoteRoot: String = "/srv/synthetic") throws -> ManagedProjectRemoteTargetRecord {
        try db.createProjectRemoteTarget(visit: visit, endpoint: endpoint(), remoteRoot: remoteRoot,
                                         hostKeySHA256: pin)
    }

    @Test("Registered-root capture resolves actual stable ID exactly; aliases and unavailable owners refuse")
    func rootDiscovery() throws {
        let db = DatabaseManager.createInMemory()
        try seed(db, root: ownRoot, stable: ownStable)
        try seed(db, root: foreignRoot, stable: "foreign-stable")
        try db.insertProject(id: "wrong-id", name: "Mismatched", path: "/synthetic/mismatch", stableId: "other")
        let generation = try #require(db.startupReadReceipt)
        let own = try capture(db, root: ownRoot)
        #expect(own.project.stableID == Data(ownStable.utf8))
        #expect(own.project.registeredRoot == Data(ownRoot.utf8))
        #expect(try db.captureProjectRemoteTargetRegistry(project: own.project, expectedGeneration: generation) == own)
        for root in ["", "/", "relative", "/synthetic/cafe\u{301}", "/synthetic/missing",
                     "/synthetic/mismatch", ownRoot + "/", "/synthetic/\u{0}"] {
            #expect(try db.captureProjectRemoteTargetRegistry(registeredRoot: root, expectedGeneration: generation) == nil)
        }
        let sql = try #require(db.db)
        try sql.run("UPDATE projects SET archived_at=100 WHERE id=?", foreignRoot)
        #expect(try db.captureProjectRemoteTargetRegistry(registeredRoot: foreignRoot, expectedGeneration: generation) == nil)
        try seed(db, root: "/synthetic/duplicate", stable: ownStable)
        #expect(try db.captureProjectRemoteTargetRegistry(registeredRoot: ownRoot, expectedGeneration: generation) == nil)
        #expect(throws: Failure.stale) {
            _ = try db.listProjectRemoteTargets(visit: own)
        }
    }

    @Test("Bounded exact-owner keyset pages; no writes, no foreign cursor, and no hidden truncation")
    func boundedPages() throws {
        let db = DatabaseManager.createInMemory()
        try seed(db, root: ownRoot, stable: ownStable)
        try seed(db, root: foreignRoot, stable: "foreign-stable")
        let own = try capture(db, root: ownRoot)
        let foreign = try capture(db, root: foreignRoot)
        var ownIDs = [UUID]()
        for i in 1...5 { ownIDs.append(try create(db, visit: own, remoteRoot: "/srv/own-\(i)").target.id) }
        let other = try create(db, visit: foreign)
        _ = try create(db, visit: foreign)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        defer { try? sql.execute("PRAGMA query_only=OFF") }
        let before = sql.totalChanges
        let first = try db.listProjectRemoteTargets(visit: own, limit: 2)
        let firstCursor = try #require(first.nextCursor)
        let second = try db.listProjectRemoteTargets(visit: own, after: firstCursor, limit: 2)
        let secondCursor = try #require(second.nextCursor)
        let last = try db.listProjectRemoteTargets(visit: own, after: secondCursor, limit: 2)
        let ids = (first.records + second.records + last.records).map { $0.target.id }
        #expect(first.records.count == 2 && second.records.count == 2 && last.records.count == 1)
        #expect(last.nextCursor == nil)
        #expect(ids == ownIDs.sorted { $0.uuidString < $1.uuidString })
        #expect(!ids.contains(other.target.id))
        #expect(sql.totalChanges == before)
        #expect(throws: Failure.stale) {
            _ = try db.listProjectRemoteTargets(visit: foreign, after: firstCursor, limit: 2)
        }
        for limit in [Int.min, 0, 101, Int.max] {
            #expect(throws: Failure.invalidInput) { _ = try db.listProjectRemoteTargets(visit: own, limit: limit) }
        }
    }

    @Test("A current page supports exact metadata CAS; stale exposed row cannot overwrite replacement")
    func pageEditCASScope() throws {
        let db = DatabaseManager.createInMemory()
        try seed(db, root: ownRoot, stable: ownStable)
        let own = try capture(db, root: ownRoot)
        let a = try create(db, visit: own)
        let b = try create(db, visit: own)
        let page = try db.listProjectRemoteTargets(visit: own)
        #expect(page.records.count == 2 && page.nextCursor == nil)
        let selected = try #require(page.records.first { $0.target.id == a.target.id })
        let updated = try db.replaceProjectRemoteTarget(selected, endpoint: endpoint(), remoteRoot: "/srv/replaced",
                                                        hostKeySHA256: pin)
        #expect(throws: Failure.stale) { try db.revokeProjectRemoteTarget(selected) }
        try db.revokeProjectRemoteTarget(b)
        let refreshed = try db.listProjectRemoteTargets(visit: own)
        #expect(refreshed.records == [updated] && refreshed.nextCursor == nil)
        // An unrelated project identity change invalidates the editor visit,
        // but not the still-current passive record in the original project.
        try seed(db, root: foreignRoot, stable: "foreign")
        #expect(throws: Failure.stale) { _ = try db.listProjectRemoteTargets(visit: own) }
        let newVisit = try capture(db, root: ownRoot)
        #expect(try db.listProjectRemoteTargets(visit: newVisit).records.map(\.target) == [updated.target])
    }

    @Test("Malformed owned lookahead is not silently omitted from a bounded page")
    func corruptLookahead() throws {
        let db = DatabaseManager.createInMemory()
        try seed(db, root: ownRoot, stable: ownStable)
        let own = try capture(db, root: ownRoot)
        _ = try create(db, visit: own)
        _ = try create(db, visit: own)
        let page = try db.listProjectRemoteTargets(visit: own, limit: 2)
        let last = try #require(page.records.last)
        let sql = try #require(db.db)
        try sql.run("UPDATE project_remote_target SET revision=2,host='u@host' WHERE id=?", last.target.id.uuidString)
        #expect(throws: Failure.unavailable) { _ = try db.listProjectRemoteTargets(visit: own, limit: 1) }
    }

    @Test("Actual keyset query uses owner+immutable ID index instead of sorting a whole project registry")
    func boundedIndexPlan() throws {
        let db = DatabaseManager.createInMemory()
        try seed(db, root: ownRoot, stable: ownStable)
        let own = try capture(db, root: ownRoot)
        _ = try create(db, visit: own)
        _ = try create(db, visit: own)
        let sql = try #require(db.db)
        let created = try #require(try sql.scalar("SELECT created_at FROM projects WHERE id=?", ownRoot) as? Int64)
        let rows = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + ProjectRemoteTargetStore.listSQL,
            Blob(bytes: Array(own.project.stableID)), Blob(bytes: Array(own.project.registeredRoot)),
            created, "", Int64(3)))
        let plan = rows.compactMap { $0.count == 4 ? $0[3] as? String : nil }.joined(separator: "\n")
        #expect(plan.contains("project_remote_target_owner"))
        #expect(!plan.contains("TEMP B-TREE"))
    }
}
