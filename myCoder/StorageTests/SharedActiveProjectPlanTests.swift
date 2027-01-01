import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Shared active project plan stays independent of originating chat proposal history")
struct SharedActiveProjectPlanTests {
    @Test("Same-project sibling independently reads latest graph beyond eight private proposal records; foreign graph and chat steps stay distinct")
    func sharedCurrentGraph() throws {
        try withFixture { f in
            let accepted = try f.acceptedPlan()
            try f.addLaterPrivateProposals(baseID: accepted.id)
            let foreign = try f.foreignPlan.appendRevision(projectID: f.otherRoot, contentMarkdown: "Foreign",
                summary: nil, source: "planner", parentRevisionID: nil, createdAt: 200)
            try f.foreignPlan.insertDecomposition(nodes: [f.node("foreign-node", root: f.otherRoot,
                revision: foreign.id, key: "N1", title: "Foreign only", order: 0, status: "pending")], edges: [])
            let steps = [TaskStep(title: "Independent chat execution step", status: .inProgress)]
            let stepJSON = try #require(SessionStepsPersistenceLogic.encode(steps))
            try f.db.setSessionSteps(sessionId: f.b, stepsJSON: stepJSON)
            let a = try f.scope(f.a), b = try f.scope(f.b), c = try f.scope(f.c, root: f.otherRoot)
            let changes = f.sql.totalChanges
            let first = try f.db.readSharedActiveProjectPlan(scope: a)
            let sibling = try f.db.readSharedActiveProjectPlan(scope: b)
            let foreignPlan = try f.db.readSharedActiveProjectPlan(scope: c)
            #expect(first.owner == a.owner && sibling.owner == b.owner && foreignPlan.owner == c.owner)
            #expect(first.storage == a.storage && sibling.storage == b.storage)
            #expect(first.revisionID == accepted.id && sibling.revisionID == accepted.id)
            #expect(first.version == accepted.version && sibling.version == accepted.version)
            #expect(first.provenance == .acceptedReceiptMatched && sibling.provenance == .acceptedReceiptMatched)
            #expect(first.items.map(\.id) == ["PREP", "N1"])
            #expect(sibling.items.map(\.id) == ["PREP", "N1"])
            #expect(sibling.items.map(\.title) == ["Prepare reused code", "Original task"])
            #expect(sibling.items.map(\.status) == ["done", "pending"])
            #expect(sibling.items[1].dependsOn == ["PREP"])
            #expect(sibling.items[1].acceptanceCriteria == ["Keep original guarantee"])
            #expect(foreignPlan.revisionID == foreign.id && foreignPlan.provenance == .currentRevision)
            #expect(foreignPlan.items.map(\.title) == ["Foreign only"])
            #expect(try f.plan.history(projectID: f.root).filter { $0.action == "strategy_plan_proposed" }.count == 12)
            let persistedSteps = try f.db.getSessionSteps(sessionId: f.b)
            #expect(persistedSteps == stepJSON)
            let reloadedSteps = SessionStepsPersistenceLogic.decode(persistedSteps)
            #expect(reloadedSteps.map(\.title) == steps.map(\.title))
            #expect(reloadedSteps.map(\.status) == steps.map(\.status))
            #expect(f.sql.totalChanges == changes)
        }
    }

    @Test("Real execution status and a later undecomposed revision remain visible without claiming the old acceptance digest")
    func progressAndSuccessorRemainVisible() throws {
        try withFixture { f in
            let accepted = try f.acceptedPlan()
            let b = try f.scope(f.b)
            let before = try f.db.readSharedActiveProjectPlan(scope: b)
            #expect(before.provenance == .acceptedReceiptMatched)
            let updated = try f.plan.updateNodeStatus(nodeID: "accepted-work", status: "running", updatedAt: 120)
            try #require(updated)
            let current = try f.db.readSharedActiveProjectPlan(scope: b)
            #expect(current.revisionID == accepted.id && current.provenance == .acceptedGraphChanged)
            #expect(current.items.map(\.status) == ["done", "running"] && current.items[1].isActive)
            let successor = try f.plan.appendRevision(projectID: f.root, contentMarkdown: "New specification",
                summary: nil, source: "planner", parentRevisionID: accepted.id, createdAt: 140)
            let undecomposed = try f.db.readSharedActiveProjectPlan(scope: b)
            #expect(undecomposed.revisionID == successor.id && undecomposed.version == successor.version)
            #expect(undecomposed.provenance == .currentRevision && undecomposed.items.isEmpty)
            try f.plan.insertDecomposition(nodes: [f.node("next", root: f.root, revision: successor.id,
                key: "NEW", title: "New work", order: 0, status: "pending")], edges: [])
            let decomposed = try f.db.readSharedActiveProjectPlan(scope: b)
            #expect(decomposed.items.map(\.id) == ["NEW"])
            #expect(decomposed.provenance == .currentRevision)
        }
    }

    @Test("Absent or ambiguous acceptance receipt never hides the real graph or claims a verified receipt")
    func unavailableReceiptLeavesGraph() throws {
        try withFixture { f in
            let initial = try f.db.readSharedActiveProjectPlan(scope: f.scope(f.b))
            #expect(initial.revisionID == nil && initial.version == nil)
            #expect(initial.provenance == .noRevision && initial.items.isEmpty)
            let rev = try f.acceptedPlan(withReceipt: false)
            let scope = try f.scope(f.b)
            let noReceipt = try f.db.readSharedActiveProjectPlan(scope: scope)
            #expect(noReceipt.revisionID == rev.id && noReceipt.items.count == 2)
            #expect(noReceipt.provenance == .acceptedReceiptUnavailable)
            try f.addAcceptanceEvent(revision: rev)
            let valid = try f.db.readSharedActiveProjectPlan(scope: scope)
            #expect(valid.provenance == .acceptedReceiptMatched)
            try f.appendHistory(id: "ambiguous", revision: rev.id, action: "strategy_plan_accepted",
                actor: "user", payload: "not valid JSON")
            let ambiguous = try f.db.readSharedActiveProjectPlan(scope: scope)
            #expect(ambiguous.revisionID == rev.id && ambiguous.items.count == 2)
            #expect(ambiguous.provenance == .acceptedReceiptUnavailable)
        }
    }

    @Test("Exact project, saved route, active owner and prepared connection prevent foreign or stale reads; cold read creates no tables")
    func exactOwnerAndNoReadRepair() throws {
        try withFixture { f in
            let accepted = try f.acceptedPlan()
            let a = try f.scope(f.a), b = try f.scope(f.b)
            let crossed = OrdinaryStoredHistoryScope(owner: .init(sessionID: f.a,
                storedProjectID: f.otherRoot, storedDirectory: f.otherRoot), storage: a.storage)
            #expect(throws: (any Error).self) { try f.db.readSharedActiveProjectPlan(scope: crossed) }
            let foreignDB = DatabaseManager.createInMemory()
            defer { foreignDB.disconnectForReset() }
            try foreignDB.insertProject(id: f.root, name: "Foreign same ID", path: f.root)
            try foreignDB.insertSession(id: f.a, projectId: f.root, title: "Foreign same chat", directory: f.root)
            #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) { try foreignDB.readSharedActiveProjectPlan(scope: a) }
            try f.db.setSessionRoute(sessionId: f.b, projectPath: f.otherRoot)
            #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) { try f.db.readSharedActiveProjectPlan(scope: b) }
            try f.db.setSessionRoute(sessionId: f.b, projectPath: f.root)
            let restored = try f.db.readSharedActiveProjectPlan(scope: f.scope(f.b))
            #expect(restored.revisionID == accepted.id)
            try f.sql.run("UPDATE main.sessions SET is_archived=1 WHERE id=?", f.b)
            #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) { try f.db.readSharedActiveProjectPlan(scope: b) }
            try f.sql.run("UPDATE main.sessions SET is_archived=0 WHERE id=?", f.b)
            let coldRoot = f.root + "/cold"
            let coldID = "cold-chat"
            try f.db.insertProject(id: coldRoot, name: "Cold", path: coldRoot)
            try f.db.insertSession(id: coldID, projectId: coldRoot, title: "Cold", directory: coldRoot)
            let cold = try f.scope(coldID, root: coldRoot)
            let coldTable = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: coldRoot) + "_spec_tz_revisions"
            let changes = f.sql.totalChanges
            #expect(try f.sql.scalar("SELECT 1 FROM main.sqlite_master WHERE name=?", coldTable) == nil)
            let absent = try f.db.readSharedActiveProjectPlan(scope: cold)
            #expect(absent.provenance == .noRevision && absent.revisionID == nil && absent.items.isEmpty)
            #expect(try f.sql.scalar("SELECT 1 FROM main.sqlite_master WHERE name=?", coldTable) == nil)
            #expect(f.sql.totalChanges == changes)
            let partialTable = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: coldRoot) + "_messages"
            try f.sql.run("CREATE TABLE \(partialTable)(id TEXT)")
            let partialNonSpec = try f.scope(coldID, root: coldRoot)
            #expect(throws: (any Error).self) { try f.db.readSharedActiveProjectPlan(scope: partialNonSpec) }
            try f.sql.run("DROP TABLE \(partialTable)")
            try f.sql.run("CREATE TABLE \(coldTable)(id TEXT)")
            let partial = try f.scope(coldID, root: coldRoot)
            #expect(throws: (any Error).self) { try f.db.readSharedActiveProjectPlan(scope: partial) }
            try f.sql.run("CREATE TABLE synthetic_shared_read_schema_change(id TEXT)")
            #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) { try f.db.readSharedActiveProjectPlan(scope: a) }
        }
    }

    @Test("Recreated same-ID selected session cannot borrow the original asynchronous read witness")
    func sameIDReplacementRetiresPhysicalRead() throws {
        try withFixture { f in
            let revision = try f.acceptedPlan()
            let original = try f.scope(f.a)
            let witness = try f.db.captureComposerLaunchStorage(scope: original, workspaceRoot: nil,
                expectedGeneration: original.storage.generation)
            let first = try f.db.readSharedActiveProjectPlan(scope: original, expectedOwner: witness)
            #expect(first.revisionID == revision.id)
            _ = try f.db.readReviewedStrategyPlanProposals(scope: original, expectedOwner: witness)
            let didDelete = try f.db.deleteSession(id: f.a)
            try #require(didDelete)
            try f.db.insertSession(id: f.a, projectId: f.root, title: "Same ID replacement", directory: f.root)
            let replacement = try f.scope(f.a)
            #expect(replacement.owner == original.owner && replacement.storage == original.storage)
            #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
                try f.db.readSharedActiveProjectPlan(scope: replacement, expectedOwner: witness)
            }
            #expect(throws: StrategyPlanError.stale) {
                try f.db.readReviewedStrategyPlanProposals(scope: replacement, expectedOwner: witness)
            }
            #expect(!(try f.db.isComposerLaunchStorageCurrent(witness)))
            let fresh = try f.db.captureComposerLaunchStorage(scope: replacement, workspaceRoot: nil,
                expectedGeneration: replacement.storage.generation)
            #expect(fresh != witness)
            let explicitlyRefreshed = try f.db.readSharedActiveProjectPlan(scope: replacement, expectedOwner: fresh)
            #expect(explicitlyRefreshed.revisionID == revision.id)
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let scratch = try TestDatabaseScratch.directory("shared-active-project-plan")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let f = try Fixture(scratch: scratch)
        defer { f.db.disconnectForReset() }
        try body(f)
    }

    private final class Fixture {
        let db: DatabaseManager
        let sql: Connection
        let root: String
        let otherRoot: String
        let a = "origin-A"
        let b = "sibling-B"
        let c = "foreign-C"
        let prefix: String
        let plan: ProjectSpecStore
        let foreignPlan: ProjectSpecStore

        init(scratch: URL) throws {
            let first = scratch.appendingPathComponent("ProjectA", isDirectory: true)
            let second = scratch.appendingPathComponent("ProjectC", isDirectory: true)
            try FileManager.default.createDirectory(at: first, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
            let root = ChatSession.normalizedPath(first.path), other = ChatSession.normalizedPath(second.path)
            let origin = "origin-A", sibling = "sibling-B", foreign = "foreign-C"
            let manager = DatabaseManager.createInMemory()
            let connection = try #require(manager.db)
            let generation = try #require(manager.startupReadReceipt)
            try manager.insertProject(id: root, name: "Shared", path: root)
            try manager.insertProject(id: other, name: "Foreign", path: other)
            try manager.insertSession(id: origin, projectId: root, title: "Origin", directory: root)
            try manager.insertSession(id: sibling, projectId: root, title: "Sibling", directory: root)
            try manager.insertSession(id: foreign, projectId: other, title: "Foreign", directory: other)
            let firstScope = try manager.readOrdinaryHistoryScope(sessionID: origin, expectedDirectory: root, expectedGeneration: generation)
            _ = try manager.prepareDirectProjectNamespace(before: firstScope)
            let foreignScope = try manager.readOrdinaryHistoryScope(sessionID: foreign, expectedDirectory: other, expectedGeneration: generation)
            _ = try manager.prepareDirectProjectNamespace(before: foreignScope)
            let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
            self.db = manager
            self.sql = connection
            self.root = root
            self.otherRoot = other
            self.prefix = prefix
            self.plan = ProjectSpecStore(db: connection, prefix: prefix)
            self.foreignPlan = ProjectSpecStore(db: connection, prefix: ProjectDatabaseManager.resolveNamespacePrefix(projectPath: other))
        }

        func scope(_ session: String, root: String? = nil) throws -> OrdinaryStoredHistoryScope {
            let generation = try #require(db.startupReadReceipt)
            return try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root ?? self.root,
                expectedGeneration: generation)
        }

        func node(_ id: String, root: String, revision: String, key: String, title: String,
                  order: Int64, status: String) -> ProjectSpecNode {
            .init(id: id, projectID: root, revisionID: revision, externalKey: key, title: title,
                description: "Typed stored detail", kind: "task", status: status, sortOrder: order,
                acceptanceCriteriaJSON: #"["Keep original guarantee"]"#, createdAt: 100, updatedAt: 100)
        }

        func acceptedPlan(withReceipt: Bool = true) throws -> ProjectSpecRevision {
            let base = try plan.appendRevision(projectID: root, contentMarkdown: "Original", summary: nil,
                source: "planner", parentRevisionID: nil, createdAt: 100)
            try plan.insertDecomposition(nodes: [node("original", root: root, revision: base.id,
                key: "OLD", title: "Previous graph", order: 0, status: "done")], edges: [])
            let accepted = try plan.appendRevision(projectID: root, contentMarkdown: "Reviewed", summary: nil,
                source: "user_accepted_strategy", parentRevisionID: base.id, createdAt: 110)
            let prep = node("accepted-prep", root: root, revision: accepted.id, key: "PREP",
                title: "Prepare reused code", order: 0, status: "done")
            let work = node("accepted-work", root: root, revision: accepted.id, key: "N1",
                title: "Original task", order: 1, status: "pending")
            let edge = ProjectSpecEdge(id: "accepted-edge", projectID: root, fromNodeID: work.id, toNodeID: prep.id,
                kind: "depends_on", createdAt: 110)
            try plan.insertDecomposition(nodes: [prep, work], edges: [edge])
            if withReceipt { try addAcceptanceEvent(revision: accepted) }
            return accepted
        }

        func addAcceptanceEvent(revision: ProjectSpecRevision) throws {
            let graph = try StrategyPlanGraph.load(sql, prefix: prefix, root: root, expectedLatestRevisionID: revision.id)
            let proposal = UUID().uuidString
            let record = StrategyAcceptanceRecord(proposalID: proposal, humanID: UUID().uuidString, humanRow: 1,
                authorizationKind: "original_expected_task", revisionID: revision.id, graphDigest: try graph.fingerprint())
            let payload = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
            try appendHistory(id: "strategy-accepted-" + proposal, revision: revision.id,
                action: "strategy_plan_accepted", actor: "user", payload: payload)
        }

        func appendHistory(id: String, revision: String, action: String, actor: String, payload: String) throws {
            try plan.appendHistory(.init(id: id, projectID: root, entityType: "spec_revision",
                entityID: revision, action: action, payloadJSON: payload, actor: actor, createdAt: 200))
        }

        func addLaterPrivateProposals(baseID: String) throws {
            for index in 0..<12 {
                try appendHistory(id: "origin-private-proposal-\(index)", revision: baseID,
                    action: "strategy_plan_proposed", actor: "orchestrator",
                    payload: #"{"presentationOwner":{"parentSessionID":"origin-A"},"privateReport":"NEVER_DISPLAY_TO_SIBLING"}"#)
            }
        }
    }
}
