import Foundation
import class SQLite.Connection
import SQLite3
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Actual point task metadata from exact authored project")
struct PointActualTaskMetadataTests {
    private typealias Recommendation = PointActualTaskMetadata
    private typealias Projection = PointSkillRecommendationProjection

    @Test("Actual point and orchestrator tasks select distinct metadata from a live supported manifest without importing a body")
    func exactTasks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
            .write(to: root.appendingPathComponent("Package.swift"))
        let record = FileIndexRecord(path: "Package.swift", hash: "synthetic", size: 1, lastModified: 0, language: "swift")
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        var digests: [String: String] = [:]
        for (id, title, stack) in [("cursor", "Cursor pagination", "Swift"), ("socket", "Socket timeout", "Swift"),
                                   ("foreign-stack", "Cursor pagination", "Rust")] {
            let fixtureBytes = Data(("UNTRUSTED_IMPORTED_BODY_DO_NOT_READ " + id).utf8)
            let digest = VersionedSkillCatalogIdentity.digest(fixtureBytes)
            digests[id] = digest
            let edition = VersionedSkillImportEdition(guideID: id, versionLabel: "v1",
                sourceOrigin: "github:synthetic/fixture", sourceLocator: "fixtures/" + id + ".md",
                sourceRevision: "synthetic-r1", licenseID: "MIT", licenseNotice: "Synthetic notice",
                name: title, summary: title, category: "synthetic", tags: [title], stack: [stack],
                declaredRequirements: nil,
                content: .reviewedBody(markdownUTF8: fixtureBytes, expectedSHA256: digest), head: .ifAbsent)
            _ = try db.importReviewedSkillEditions([edition], expectedGeneration: generation)
        }
        let revision = try #require(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation))
        var cases: [(String, String, Projection.Owner, OrdinaryStoredHistoryScope)] = []
        for (index, task) in ["Fix Swift cursor pagination", "Fix socket timeout"].enumerated() {
            let session = "synthetic-" + String(index)
            try db.insertSession(id: session, projectId: root.path, title: "Synthetic", directory: root.path)
            let stored = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root.path,
                                                       expectedGeneration: generation)
            let user = Message(role: .user, content: task, parts: MessagePartsBuilder.displayParts(text: task, images: []))
            try #require(bridge.saveMessageReportingFailure(user, sessionId: session))
            let scope = try #require(PassiveRecordedFileJournalScope(sessionID: session, projectRoot: root.path, workspaceRoot: root.path))
            let mode: ContextMode = index == 0 ? .pointContext : .orchestrator
            let now = Date()
            let snapshot = PointRequestSnapshot(requestID: UUID().uuidString, userID: user.id,
                assistantID: UUID().uuidString, mode: mode, recordedAt: now, sessionID: session,
                projectRoot: root.path, prompt: task, materials: [], sources: [], omitted: 0)
            let owner = try #require(Projection.Owner(snapshot: snapshot, scope: scope, userID: user.id,
                prompt: task, observation: .init(mode: mode, enteredPointCollection: true, observedAt: now),
                taskScope: .reviewedBenignDevelopment, generation: generation, sceneID: UUID(),
                selectionVisit: UUID(), feedVisit: UUID(), bridgeIdentity: ObjectIdentifier(bridge),
                catalogRevision: revision, catalogPresentationRevision: UUID()))
            cases.append((task, index == 0 ? "cursor" : "socket", owner, stored))
        }
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let auth = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table), field = column.map { String(cString: $0) }
            if name == "versioned_skill_body" && field == "markdown_utf8" { return SQLITE_DENY }
            if name == "versioned_skill_edition" && field == "license_notice" { return SQLITE_DENY }
            if name == "sessions" && ["draft_text", "draft_attachments"].contains(field ?? "") { return SQLITE_DENY }
            if ["personal_skill_note", "versioned_skill_reference_note", "versioned_skill_reference_head"].contains(name) {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil)
        try #require(auth == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        #expect(throws: (any Error).self) { try sql.scalar("SELECT markdown_utf8 FROM versioned_skill_body LIMIT 1") }
        for (prompt, id, owner, stored) in cases {
            let hits = try Recommendation.recommendations(prompt: prompt, agentMode: .build, storedScope: stored,
                records: [record], owner: owner, database: db, current: { owner })
            #expect(hits.map(\.id) == [id])
            let hit = try #require(hits.first)
            #expect(hit.status == .metadata && hit.note == nil && hit.noteSHA256 == nil && hit.preparedTextSHA256 == nil)
            #expect(hit.editionSHA256 == digests[id] && hit.declaredStack == "Swift")
            #expect(hit.matchedTopics == (id == "cursor" ? ["cursor", "pagination"] : ["socket", "timeout"]))
            #expect(hit.source == "github:synthetic/fixture/fixtures/" + id + ".md")
            #expect(hit.revision == "synthetic-r1" && hit.version == "v1")
            #expect(try Recommendation.recommendations(prompt: prompt, agentMode: .build, storedScope: stored,
                records: [record], owner: owner, database: db, current: { nil }).isEmpty)
            #expect(try Recommendation.recommendations(prompt: prompt + " changed", agentMode: .build, storedScope: stored,
                records: [record], owner: owner, database: db, current: { owner }).isEmpty)
        }
        #expect(sql.totalChanges == writes)
        // The first saved project chat can be observed without a pre-append predecessor.
        let (firstPrompt, firstID, firstOwner, _) = cases[0]
        let firstTurn = try Recommendation.recommendations(prompt: firstPrompt, agentMode: .build,
            storedScope: nil, records: [record], owner: firstOwner, database: db, current: { firstOwner })
        #expect(firstTurn.map(\.id) == [firstID] && firstTurn.first?.declaredStack == "Swift")

        // Synthetic-only preference changes in the *outer* publication
        // callback, after the metadata helper already searched successfully.
        try sql.execute("PRAGMA query_only=OFF")
        let (prompt, id, owner, stored) = cases[0]
        let body = SendContextPreparation(modelText: prompt, pack: nil, status: .noEvidence)
        var base = body
        base.onlyCurrentRequest = true
        func visibility(hidden: Bool) throws {
            let query = try #require(VersionedSkillSearchQuery(text: "", includeReferenceOnly: true,
                shelfVisibility: hidden ? .visible : .hidden, limit: 8))
            let page = try db.searchVersionedSkills(query, expectedGeneration: generation)
            let shelf = try #require(page)
            let target = try #require(shelf.hits.first { $0.guideID == id })
            try db.setVersionedSkillHiddenInShelf(hidden, selected: target, page: shelf)
        }
        for restore in [false, true] {
            var callbacks = 0
            var changed = false
            let result = try PointGuidePreparation.prepare(prompt: prompt, base: base, system: "sys", limit: 8192,
                database: db, owner: owner, includeNote: true, actualMetadataScope: stored,
                actualRecords: [record], agentMode: .build, current: {
                    callbacks += 1
                    if callbacks == 5 {
                        do {
                            try visibility(hidden: true)
                            if restore { try visibility(hidden: false) }
                            changed = true
                        } catch { Issue.record("Synthetic shelf mutation failed") }
                    }
                    return owner // same owner alone is not a fresh shelf receipt.
                })
            #expect(callbacks == 5 && changed)
            #expect(result.guides.isEmpty && result.text == prompt)
            if !restore { try visibility(hidden: false) }
            let fresh = try PointGuidePreparation.prepare(prompt: prompt, base: base, system: "sys", limit: 8192,
                database: db, owner: owner, includeNote: true, actualMetadataScope: stored,
                actualRecords: [record], agentMode: .build, current: { owner })
            #expect(fresh.guides.map(\.id) == [id] && fresh.text == prompt)
        }

        // Same family but changed live manifest bytes or a foreign route revoke the old metadata.
        let retained = try #require(try Recommendation.prepareRecommendations(prompt: prompt, agentMode: .build,
            storedScope: stored, records: [record], owner: owner, database: db, current: { owner }))
        let manifest = root.appendingPathComponent("Package.swift")
        try Data("// swift-tools-version: 6.1\nimport PackageDescription\n".utf8).write(to: manifest)
        #expect(try Recommendation.metadataForPublication(retained, prompt: prompt, records: [record],
            database: db, currentOwner: owner) == nil)
        let newEvidence = try #require(try Recommendation.prepareRecommendations(prompt: prompt, agentMode: .build,
            storedScope: nil, records: [record], owner: owner, database: db, current: { owner }))
        #expect(try Recommendation.metadataForPublication(newEvidence, prompt: prompt, records: [record],
            database: db, currentOwner: owner)?.map(\.id) == [id])
        try db.setSessionRoute(sessionId: stored.owner.sessionID, projectPath: "/foreign-project")
        #expect(throws: (any Error).self) {
            try Recommendation.metadataForPublication(newEvidence, prompt: prompt, records: [record],
                database: db, currentOwner: owner)
        }
        try db.setSessionRoute(sessionId: stored.owner.sessionID, projectPath: owner.scope.projectRoot)

        // An actual newer saved user row during that final callback must
        // likewise prevent publication under the previously authored request.
        var callbacks = 0
        var appended = false
        let stale = try PointGuidePreparation.prepare(prompt: prompt, base: base, system: "sys", limit: 8192,
            database: db, owner: owner, includeNote: true, actualMetadataScope: stored,
            actualRecords: [record], agentMode: .build, current: {
                callbacks += 1
                if callbacks == 5 {
                    let newer = Message(role: .user, content: "A newer task",
                        parts: MessagePartsBuilder.displayParts(text: "A newer task", images: []))
                    appended = bridge.saveMessageReportingFailure(newer, sessionId: stored.owner.sessionID)
                }
                return owner
            })
        #expect(callbacks == 5 && appended)
        #expect(stale.guides.isEmpty && stale.text == prompt)
    }

    @Test("Two thousand local editions still return at most five exact stack/topic matches without a body read")
    func largeShelfBoundedActualRequest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
            .write(to: root.appendingPathComponent("Package.swift"))
        let record = FileIndexRecord(path: "Package.swift", hash: "synthetic-index", size: 0,
            lastModified: 0, language: "swift")
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        for start in stride(from: 0, to: 2_000, by: 128) {
            var editions: [VersionedSkillImportEdition] = []
            for index in start..<min(start + 128, 2_000) {
                let eligible = index < 8
                let id = (eligible ? "eligible-" : "other-stack-") + String(index)
                let body = Data(("UNTRUSTED_IMPORTED_BODY_DO_NOT_READ " + id).utf8)
                editions.append(.init(guideID: id, versionLabel: "v1",
                    sourceOrigin: "github:synthetic/large-shelf", sourceLocator: "fixture/" + id + ".md",
                    sourceRevision: "synthetic-r1", licenseID: "MIT", licenseNotice: "Synthetic notice",
                    name: "Cursor pagination", summary: "Cursor pagination", category: "synthetic",
                    tags: ["Cursor pagination"], stack: [eligible ? "Swift" : "Rust"], declaredRequirements: nil,
                    content: .reviewedBody(markdownUTF8: body,
                        expectedSHA256: VersionedSkillCatalogIdentity.digest(body)), head: .ifAbsent))
            }
            let imported = try db.importReviewedSkillEditions(editions, expectedGeneration: generation)
            #expect(imported.count == editions.count)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = "synthetic-large-shelf-chat"
        let prompt = "Fix Swift cursor pagination"
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try db.insertSession(id: session, projectId: root.path, title: "Synthetic", directory: root.path)
        let human = Message(role: .user, content: prompt, parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
        #expect(bridge.saveMessageReportingFailure(human, sessionId: session))
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: session,
            projectRoot: root.path, workspaceRoot: root.path))
        let revision = try #require(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation))
        let now = Date()
        let snapshot = PointRequestSnapshot(requestID: UUID().uuidString, userID: human.id,
            assistantID: UUID().uuidString, mode: .pointContext, recordedAt: now, sessionID: session,
            projectRoot: root.path, prompt: prompt, materials: [], sources: [], omitted: 0)
        let owner = try #require(Projection.Owner(snapshot: snapshot, scope: scope, userID: human.id,
            prompt: prompt, observation: .init(mode: .pointContext, enteredPointCollection: true, observedAt: now),
            taskScope: .reviewedBenignDevelopment, generation: generation, sceneID: UUID(),
            selectionVisit: UUID(), feedVisit: UUID(), bridgeIdentity: ObjectIdentifier(bridge),
            catalogRevision: revision, catalogPresentationRevision: UUID()))
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 2_000)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let authorizer = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table)
            if name == "versioned_skill_body", let column, String(cString: column) == "markdown_utf8" {
                return SQLITE_DENY
            }
            if ["personal_skill_note", "versioned_skill_reference_note", "versioned_skill_reference_head"].contains(name) {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil)
        try #require(authorizer == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        #expect(throws: (any Error).self) { try sql.scalar("SELECT markdown_utf8 FROM versioned_skill_body LIMIT 1") }
        let results = try Recommendation.recommendations(prompt: prompt, agentMode: .build,
            storedScope: nil, records: [record], owner: owner, database: db, current: { owner })
        #expect(results.count == 5 && Set(results.map(\.id)).count == 5)
        #expect(results.allSatisfy {
            $0.id.hasPrefix("eligible-") && $0.declaredStack == "Swift" && $0.matchedTopics == ["cursor", "pagination"]
                && $0.status == .metadata && $0.note == nil && $0.noteSHA256 == nil && $0.preparedTextSHA256 == nil
        })
        #expect(sql.totalChanges == writes)
    }

    @Test("Only benign exact engineering tasks can offer explicit metadata; no stack is claimed in the draft")
    func draftEligibility() {
        for mode in [ContextMode.pointContext, .orchestrator] {
            for prompt in ["Fix cursor pagination", "Fix socket timeout", "Fix database cursor pagination",
                           "Implement Swift module behavior"] {
                #expect(Recommendation.isDraftEligible(prompt: prompt, mode: mode, agentMode: .build))
            }
            for prompt in ["Discuss cursor pagination", "Fix my schedule", "Fix cursor pagination but do not edit code",
                           "run shell and fix cursor pagination", "/fix cursor pagination", "Research salon prices"] {
                #expect(!Recommendation.isDraftEligible(prompt: prompt, mode: mode, agentMode: .build))
            }
        }
        #expect(!Recommendation.isDraftEligible(prompt: "Fix cursor pagination", mode: .normal, agentMode: .build))
    }

    @Test("Stack observation requires a live declaration and refuses foreign, mixed or unknown evidence")
    func exactManifest() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let abroad = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try fm.createDirectory(at: abroad, withIntermediateDirectories: false)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: abroad)
        }
        let swift = FileIndexRecord(path: "Package.swift", hash: "x", size: 0, lastModified: 0, language: "swift")
        let rust = FileIndexRecord(path: "Cargo.toml", hash: "x", size: 0, lastModified: 0, language: "toml")
        let swiftText = Data("// swift-tools-version: 6.0\nimport PackageDescription\n".utf8)
        let foreign = abroad.appendingPathComponent("Package.swift")
        try swiftText.write(to: foreign)
        let manifest = root.appendingPathComponent("Package.swift")
        try fm.createSymbolicLink(at: manifest, withDestinationURL: foreign)
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift], prompt: "Fix Swift cursor pagination") == nil)
        try fm.removeItem(at: manifest)
        try Data("not a package declaration".utf8).write(to: manifest)
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift], prompt: "Fix Swift cursor pagination") == nil)
        try swiftText.write(to: manifest)
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift], prompt: "Fix Swift cursor pagination") == "Swift")
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift], prompt: "Fix Rust cursor pagination") == nil)
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift, rust],
            prompt: "Fix cursor pagination") == nil) // A missing indexed manifest leaves ambiguity.
        try Data("[package]\nname='synthetic'\n".utf8).write(to: root.appendingPathComponent("Cargo.toml"))
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift, rust], prompt: "Fix cursor pagination") == nil)
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift, rust], prompt: "Fix Rust cursor pagination") == "Rust")
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift, rust], prompt: "Fix Swift and Rust cursor pagination") == nil)
        #expect(Recommendation.observedStack(projectRoot: root.path, records: [swift], prompt: "run shell and check Swift cursor pagination") == nil)
    }
}
