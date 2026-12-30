import Foundation
import SQLite3
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Ordinary typed verified-stack inert metadata for actual H05 owner")
struct OrdinaryProjectMetadataShortlistTests {
    private typealias Gate = TaskGuidanceOwnerReceipt

    @Test("Real ordinary pair gets only stack-scoped local metadata; active scope and plan stay unchanged")
    func activeOwnedMetadata() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let sql = try #require(f.db.db)
        let denied = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table)
            if name == "versioned_skill_body", let column, String(cString: column) == "markdown_utf8" {
                return SQLITE_DENY
            }
            if ["personal_skill_note", "versioned_skill_reference_note", "versioned_skill_reference_head"].contains(name) {
                return SQLITE_DENY
            }
            if name.hasSuffix("_file_index"), let column, String(cString: column) == "text" {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil)
        try #require(denied == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let prepared = try #require(try OrdinaryProjectMetadataShortlist.prepare(bound: f.bound, proof: f.proof,
            rawPrompt: f.prompt, database: f.db))
        #expect(prepared.verifiedStack == Data("Swift".utf8))
        #expect(f.scope.verifiedStack == nil && f.bound.pending.scope == f.scope)
        #expect(f.plan.receipt.recommendation.catalogHint?.verifiedStack == nil)
        let result = try #require(try OrdinaryProjectMetadataShortlist.metadataForPublication(prepared,
            proof: f.proof, rawPrompt: f.prompt, database: f.db, turn: f.turn, phases: f.phases,
            current: { f.scope }))
        #expect(result.map { $0.edition.guideID } == ["swift-pagination"])
        #expect(result.first?.exactDeclaredStack == "Swift")
        #expect(result.first?.matchedTopics.map(\.token) == ["cursor", "pagination"])
        #expect(sql.totalChanges == writes)
        #expect(try OrdinaryProjectMetadataShortlist.metadataForPublication(prepared,
            proof: f.proof, rawPrompt: f.prompt, database: f.db, turn: f.turn, phases: f.phases,
            current: { nil }) == nil)
        try sql.execute("PRAGMA query_only=OFF")
        try Data("// swift-tools-version:6.1\nimport PackageDescription\n".utf8).write(to: f.manifest)
        #expect(try OrdinaryProjectMetadataShortlist.metadataForPublication(prepared,
            proof: f.proof, rawPrompt: f.prompt, database: f.db, turn: f.turn, phases: f.phases,
            current: { f.scope }) == nil)
    }

    @Test("Cold index and foreign stored route refuse inert metadata without provisioning schema")
    func missingOrForeignIndex() throws {
        let cold = try Fixture(indexed: false)
        defer { cold.cleanup() }
        let sql = try #require(cold.db.db)
        let cookie = try sql.scalar("PRAGMA schema_version") as? Int64
        #expect(try OrdinaryProjectMetadataShortlist.prepare(bound: cold.bound, proof: cold.proof,
            rawPrompt: cold.prompt, database: cold.db) == nil)
        #expect(try sql.scalar("PRAGMA schema_version") as? Int64 == cookie)
        let active = try Fixture()
        defer { active.cleanup() }
        try active.db.setSessionRoute(sessionId: active.scope.storedOwner.sessionID, projectPath: "/foreign-test")
        #expect(try OrdinaryProjectMetadataShortlist.prepare(bound: active.bound, proof: active.proof,
            rawPrompt: active.prompt, database: active.db) == nil)
    }

    @MainActor private final class Fixture {
        let db = DatabaseManager.createInMemory()
        let phases = TurnPhaseCenter()
        let root: URL
        let manifest: URL
        let scope: Gate.Scope
        let bound: Gate.Bound
        let proof: OrdinaryWireAuthoredProof
        let turn: TurnPhaseCenter.Turn
        let plan: TaskGuidanceCardPlan.Plan
        let prompt = "Fix Swift cursor pagination"
        let bridge: DatabaseBridge

        init(indexed: Bool = true) throws {
            let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            root = directory
            manifest = directory.appendingPathComponent("Package.swift")
            try Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8).write(to: manifest)
            bridge = DatabaseBridge(db: db, projectHomeDirectory: directory)
            let session = UUID().uuidString
            try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
            try db.insertSession(id: session, projectId: root.path, title: "Synthetic", directory: root.path)
            if indexed {
                ProjectFileIndexStore.save(projectPath: root.path, records: [
                    .init(path: "Package.swift", hash: "synthetic", size: 1, lastModified: 0,
                        language: "swift", searchableText: "PRIVATE_INDEX_BODY_DO_NOT_READ")
                ], database: db)
            }
            let generation = try #require(db.startupReadReceipt)
            for (id, stack) in [("swift-pagination", "Swift"), ("rust-pagination", "Rust")] {
                let data = Data(("UNTRUSTED_IMPORTED_BODY_DO_NOT_READ " + id).utf8)
                _ = try db.importReviewedSkillEditions([.init(guideID: id, versionLabel: "v1",
                    sourceOrigin: "github:synthetic/ordinary-reference", sourceLocator: id + ".md",
                    sourceRevision: "synthetic-r1", licenseID: "MIT", licenseNotice: "Synthetic notice",
                    name: "Cursor pagination", summary: "Cursor pagination", category: "synthetic",
                    tags: ["Cursor pagination"], stack: [stack], declaredRequirements: nil,
                    content: .reviewedBody(markdownUTF8: data, expectedSHA256: VersionedSkillCatalogIdentity.digest(data)),
                    head: .ifAbsent)], expectedGeneration: generation)
            }
            let stored = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path,
                expectedGeneration: generation)
            let taskID = UUID()
            let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
                feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity, sessionID: Data(session.utf8),
                projectRoot: Data(root.path.utf8), taskID: taskID)
            let route = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
                apiKey: nil, model: "synthetic"), providerID: "synthetic", modelID: "synthetic"))
            let stage = TaskGuidanceStageContext(scope: .existingChange, stage: .implementAtom)
            scope = try #require(Gate.Scope(owner: owner, backendProjectEpoch: UUID(), backendChatEpoch: 1,
                bridge: ObjectIdentifier(bridge), storedOwner: stored.owner, storage: stored.storage,
                contextMode: .normal, agentMode: .build, route: route, stage: stage, verifiedStack: nil))
            let userID = taskID.uuidString
            let pending = try #require(Gate.capture(scope: scope, origin: .human, userID: userID, prompt: prompt))
            let user = Message(id: userID, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
            #expect(bridge.saveMessageReportingFailure(user, sessionId: session))
            let observation = try db.readTaskGuidanceLatestHuman(owner: stored.owner,
                expectedStorage: stored.storage, userID: userID, rawAuthoredText: prompt)
            let authored = try #require(Gate.observePersistedHuman(pending, scope: scope, observation: observation))
            let assistantID = UUID().uuidString
            turn = phases.begin(sessionID: session, assistantID: assistantID)
            try db.insertMessage(id: assistantID, sessionId: session, role: "assistant", content: "", isFinished: false)
            let snapshot = try db.readOrdinaryStoredHistory(owner: stored.owner, expectedStorage: stored.storage,
                includeOrdinaryWireLedger: true)
            bound = try #require(Gate.bind(authored, scope: scope, snapshot: snapshot, turn: turn, phases: phases))
            plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build,
                taskOwner: owner, context: stage)
            let currentUser = OrdinaryWireHistory.CurrentUser(sessionID: session, rowID: userID, content: .init(prompt))
            let projected = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: stored.owner,
                expectedStorage: stored.storage, currentUser: currentUser,
                boundary: .persistedCurrentTurn(rawAuthoredText: prompt, assistantID: assistantID,
                    assistantPlaceholderBody: "", knownNotices: []))
            proof = try #require(projected.currentAuthoredProof)
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }
}
