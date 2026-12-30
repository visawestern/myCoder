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

    @Test("Pre-composer exact saved owner reads fixed live manifest proof without DDL and detects same-family change")
    func ownedStackBeforeHuman() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) } // best-effort: isolated test directory only.
        let manifest = root.appendingPathComponent("Package.swift")
        let bytes = Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
        try bytes.write(to: manifest)
        let database = DatabaseManager.createInMemory()
        let session = UUID().uuidString
        let foreignSession = UUID().uuidString
        try database.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try database.insertSession(id: session, projectId: root.path, title: "Synthetic", directory: root.path)
        try database.insertSession(id: foreignSession, projectId: root.path, title: "Other synthetic chat", directory: root.path)
        let generation = try #require(database.startupReadReceipt)
        let sql = try #require(database.db)
        let cold = try database.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path,
            expectedGeneration: generation)
        let cookie = try sql.scalar("PRAGMA schema_version") as? Int64
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: cold,
            prompt: "Fix Swift pagination", database: database) == nil)
        #expect(try sql.scalar("PRAGMA schema_version") as? Int64 == cookie)
        ProjectFileIndexStore.save(projectPath: root.path, records: [
            .init(path: "Package.swift", hash: VersionedSkillCatalogIdentity.digest(bytes), size: bytes.count,
                lastModified: 0, language: "swift", searchableText: "DO_NOT_READ_INDEXED_BODY")
        ], database: database)
        let live = try database.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path,
            expectedGeneration: generation)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: cold,
            prompt: "Fix Swift pagination", database: database) == nil)
        let allowed = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            if action == SQLITE_READ, let table, let column,
               String(cString: table).hasSuffix("_file_index"), String(cString: column) == "text" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(allowed == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        try sql.execute("PRAGMA query_only=ON")
        let changes = sql.totalChanges
        let before = try ProjectStackMetadataEvidence.observeOwned(scope: live, prompt: "Fix Swift pagination", database: database)
        let first = try #require(before)
        #expect(first.verifiedStack == "Swift" && first.belongs(toRoot: Data(root.path.utf8)))
        let foreign = try database.readOrdinaryHistoryScope(sessionID: foreignSession, expectedDirectory: root.path,
            expectedGeneration: generation)
        #expect(first.matchesRegisteredOwner(live.owner, storage: live.storage, root: Data(root.path.utf8)))
        #expect(!first.matchesRegisteredOwner(foreign.owner, storage: foreign.storage, root: Data(root.path.utf8)))
        let rawRecords = try database.readTaskGuidanceOwnedStackManifestRecords(scope: live)
        let records = try #require(rawRecords)
        let raw = try #require(ProjectStackMetadataEvidence.observe(projectRoot: root.path, records: records,
            prompt: "Fix Swift pagination"))
        #expect(raw.matchesPhysicalManifest(first))
        #expect(!raw.matchesRegisteredOwner(live.owner, storage: live.storage, root: Data(root.path.utf8)))
        let route = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: nil, model: "fixture"), providerID: "fixture", modelID: "fixture"))
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity, sessionID: Data(session.utf8),
            projectRoot: Data(root.path.utf8), taskID: UUID())
        let makeScope: (ProjectStackMetadataEvidence) -> Gate.Scope? = { evidence in
            .init(owner: owner, backendProjectEpoch: UUID(), backendChatEpoch: 1, bridge: ObjectIdentifier(bridge),
                storedOwner: live.owner, storage: live.storage, contextMode: .normal, agentMode: .build,
                route: route, stage: .init(scope: .existingChange), verifiedStack: "Swift", stackEvidence: evidence)
        }
        #expect(makeScope(first) != nil)
        #expect(makeScope(raw) == nil)
        let repeated = try ProjectStackMetadataEvidence.observeOwned(scope: live, prompt: "Fix Swift pagination", database: database)
        #expect(repeated?.manifestIdentitySHA256 == first.manifestIdentitySHA256)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live, prompt: "Fix Rust pagination", database: database) == nil)
        try Data("// swift-tools-version: 6.1\nimport PackageDescription\n".utf8).write(to: manifest)
        let after = try ProjectStackMetadataEvidence.observeOwned(scope: live, prompt: "Fix Swift pagination", database: database)
        let changed = try #require(after)
        #expect(changed.verifiedStack == first.verifiedStack)
        #expect(changed != first && changed.manifestIdentitySHA256 != first.manifestIdentitySHA256)
        #expect(sql.totalChanges == changes)
        try sql.execute("PRAGMA query_only=OFF")
        try sql.run("UPDATE main.sessions SET is_archived=1 WHERE id=? COLLATE BINARY", session)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live,
            prompt: "Fix Swift pagination", database: database) == nil)
        try sql.run("UPDATE main.sessions SET is_archived=0,parent_session_id=? WHERE id=? COLLATE BINARY", foreignSession, session)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live,
            prompt: "Fix Swift pagination", database: database) == nil)
        try sql.run("UPDATE main.sessions SET parent_session_id=NULL,subagent_status='completed' WHERE id=? COLLATE BINARY", session)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live,
            prompt: "Fix Swift pagination", database: database) == nil)
        try sql.run("UPDATE main.sessions SET subagent_status=NULL WHERE id=? COLLATE BINARY", session)
        try sql.run("UPDATE main.projects SET archived_at=1 WHERE id=? COLLATE BINARY", root.path)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live,
            prompt: "Fix Swift pagination", database: database) == nil)
        try sql.run("UPDATE main.projects SET archived_at=NULL WHERE id=? COLLATE BINARY", root.path)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live,
            prompt: "Fix Swift pagination", database: database) != nil)
        try database.setSessionRoute(sessionId: session, projectPath: "/foreign-test")
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: live,
            prompt: "Fix Swift pagination", database: database) == nil)
    }

    @Test("Nested-only or multiple families do not infer active stack unless the human names one; inert metadata stays independent")
    func ownedStackSpecificity() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("vendor", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) } // best-effort: isolated synthetic project only.
        let swift = Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
        let rust = Data("[package]\nname = \"fixture\"\n".utf8)
        try swift.write(to: nested.appendingPathComponent("Package.swift"))
        let db = DatabaseManager.createInMemory()
        let session = UUID().uuidString
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try db.insertSession(id: session, projectId: root.path, title: "Synthetic", directory: root.path)
        let generation = try #require(db.startupReadReceipt)
        let swiftRecord = FileIndexRecord(path: "vendor/Package.swift", hash: VersionedSkillCatalogIdentity.digest(swift),
            size: swift.count, lastModified: 0, language: "swift")
        ProjectFileIndexStore.save(projectPath: root.path, records: [swiftRecord], database: db)
        let first = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path, expectedGeneration: generation)
        #expect(ProjectStackMetadataEvidence.observe(projectRoot: root.path, records: [swiftRecord],
            prompt: "Fix pagination")?.verifiedStack == "Swift")
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: first, prompt: "Fix pagination", database: db) == nil)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: first, prompt: "Fix Swift pagination",
            database: db)?.verifiedStack == "Swift")
        try rust.write(to: root.appendingPathComponent("Cargo.toml"))
        let rustRecord = FileIndexRecord(path: "Cargo.toml", hash: VersionedSkillCatalogIdentity.digest(rust),
            size: rust.count, lastModified: 0, language: "toml")
        ProjectFileIndexStore.save(projectPath: root.path, records: [swiftRecord, rustRecord], database: db)
        let mixed = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path, expectedGeneration: generation)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: mixed, prompt: "Fix pagination", database: db) == nil)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: mixed, prompt: "Fix Swift Rust pagination", database: db) == nil)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: mixed, prompt: "Fix Rust pagination",
            database: db)?.verifiedStack == "Rust")
        ProjectFileIndexStore.save(projectPath: root.path, records: [rustRecord], database: db)
        let rootOnly = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path, expectedGeneration: generation)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: rootOnly, prompt: "Fix pagination",
            database: db)?.verifiedStack == "Rust")
    }

    @Test("A common go verb cannot select nested Go or override another explicitly named active family")
    func ownedStackGoSpecificity() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("vendor", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) } // best-effort: isolated synthetic project only.
        let go = Data("module example.test/fixture\n".utf8)
        let rust = Data("[package]\nname = \"fixture\"\n".utf8)
        try go.write(to: nested.appendingPathComponent("go.mod"))
        try rust.write(to: root.appendingPathComponent("Cargo.toml"))
        let db = DatabaseManager.createInMemory()
        let session = UUID().uuidString
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try db.insertSession(id: session, projectId: root.path, title: "Synthetic", directory: root.path)
        let generation = try #require(db.startupReadReceipt)
        let goRecord = FileIndexRecord(path: "vendor/go.mod", hash: VersionedSkillCatalogIdentity.digest(go),
            size: go.count, lastModified: 0, language: "go")
        let rustRecord = FileIndexRecord(path: "Cargo.toml", hash: VersionedSkillCatalogIdentity.digest(rust),
            size: rust.count, lastModified: 0, language: "toml")
        ProjectFileIndexStore.save(projectPath: root.path, records: [goRecord], database: db)
        let nestedOnly = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path, expectedGeneration: generation)
        #expect(ProjectStackMetadataEvidence.observe(projectRoot: root.path, records: [goRecord],
            prompt: "Fix pagination and go over tests")?.verifiedStack == "Go")
        for vague in ["Fix pagination and go over tests", "Go over tests", "Fix pagination and Go over tests"] {
            #expect(try ProjectStackMetadataEvidence.observeOwned(scope: nestedOnly, prompt: vague, database: db) == nil)
        }
        for literal in ["Fix Go pagination", "Fix golang pagination", "Fix go module pagination"] {
            #expect(try ProjectStackMetadataEvidence.observeOwned(scope: nestedOnly,
                prompt: literal, database: db)?.verifiedStack == "Go")
        }
        ProjectFileIndexStore.save(projectPath: root.path, records: [goRecord, rustRecord], database: db)
        let mixed = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path, expectedGeneration: generation)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: mixed,
            prompt: "Fix pagination and go over tests", database: db) == nil)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: mixed,
            prompt: "Fix Rust pagination and go over tests", database: db)?.verifiedStack == "Rust")
        try go.write(to: root.appendingPathComponent("go.mod"))
        let rootGo = FileIndexRecord(path: "go.mod", hash: VersionedSkillCatalogIdentity.digest(go),
            size: go.count, lastModified: 0, language: "go")
        ProjectFileIndexStore.save(projectPath: root.path, records: [rootGo], database: db)
        let soleRoot = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path, expectedGeneration: generation)
        #expect(try ProjectStackMetadataEvidence.observeOwned(scope: soleRoot,
            prompt: "Fix pagination and go over tests", database: db)?.verifiedStack == "Go")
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
