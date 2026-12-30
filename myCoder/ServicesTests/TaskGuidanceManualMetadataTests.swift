import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Explicit saved-human task-specific manual skill metadata")
struct TaskGuidanceManualMetadataTests {
    private typealias Shortlist = TaskGuidanceMetadataShortlist
    private typealias OwnerGate = TaskGuidanceOwnerReceipt

    @MainActor
    private struct Fixture {
        let database: DatabaseManager
        let bridge: DatabaseBridge
        let generation: DatabaseStartupReadReceipt
        let phases = TurnPhaseCenter()

        init() throws {
            let database = DatabaseManager.createInMemory()
            try #require(database.isInMemory && database.dbPath == ":memory:")
            self.database = database
            bridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: "/synthetic"))
            generation = try #require(database.startupReadReceipt)
            try database.insertProject(id: "fixture", name: "Synthetic", path: "/synthetic")
        }

        /// - Input: exact unique synthetic chat and raw request, separately verified stack.
        /// - Output: physical authored capture and corresponding canonical task plan.
        /// - What: persist the genuine text-only human row and observe it with the bounded reader;
        ///   no assistant nonce, full history or provider.
        /// - Dependencies: actual DatabaseBridge, bounded reader, TaskGuidanceOwnerReceipt.
        func authored(chat: String, prompt: String, stack: String? = "swift") throws
            -> (OwnerGate.AuthoredObservation, TaskGuidanceCardPlan.Plan) {
            try database.insertSession(id: chat, projectId: "fixture", title: "Synthetic", directory: "/synthetic")
            let saved = try database.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: "/synthetic",
                expectedGeneration: generation)
            let task = UUID()
            let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
                feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity, sessionID: Data(chat.utf8),
                projectRoot: Data("/synthetic".utf8), taskID: task)
            let route = try #require(OwnerGate.RouteIdentity(route: .openAICompatible(
                baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "synthetic"),
                providerID: "synthetic", modelID: "synthetic"))
            let stage = TaskGuidanceStageContext(scope: .existingChange, stage: .implementAtom)
            let scope = try #require(OwnerGate.Scope(owner: owner, backendProjectEpoch: UUID(), backendChatEpoch: 1,
                bridge: ObjectIdentifier(bridge), storedOwner: saved.owner, storage: saved.storage,
                contextMode: .pointContext, agentMode: .build, route: route, stage: stage, verifiedStack: stack))
            let pending = try #require(OwnerGate.capture(scope: scope, origin: .human, userID: task.uuidString, prompt: prompt))
            let user = Message(id: task.uuidString, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
            try #require(bridge.saveMessageReportingFailure(user, sessionId: chat))
            let observation = try database.readTaskGuidanceLatestHuman(owner: saved.owner,
                expectedStorage: saved.storage, userID: user.id, rawAuthoredText: prompt)
            let authored = try #require(OwnerGate.observePersistedHuman(pending, scope: scope, observation: observation))
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build,
                taskOwner: owner, context: stage, verifiedStack: stack)
            #expect(phases.turn(for: chat) == nil)
            return (authored, plan)
        }

        /// - Input: inert synthetic guide metadata and exact source/version/body digest.
        /// - Output: actual imported catalog metadata row for the private fixture.
        /// - What: never use a live catalog, installed skill or actual guide body.
        /// - Dependencies: reviewed synthetic fixture import.
        func guide(_ id: String, title: String, stack: String) throws -> VersionedSkillImportReceipt {
            let bytes = Data("SYNTHETIC_BODY_DO_NOT_READ \(id)".utf8)
            let request = VersionedSkillImportEdition(guideID: id, versionLabel: "v1",
                sourceOrigin: "synthetic", sourceLocator: "fixture/" + id + ".md", sourceRevision: "rev-v1",
                licenseID: "MIT", licenseNotice: "Synthetic only", name: title, summary: title,
                category: "synthetic", tags: [title], stack: [stack], declaredRequirements: nil,
                content: .reviewedBody(markdownUTF8: bytes, expectedSHA256: VersionedSkillCatalogIdentity.digest(bytes)),
                head: .ifAbsent)
            let imported = try database.importReviewedSkillEditions([request], expectedGeneration: generation)
            return try #require(imported.first)
        }

        /// - Input: prior authored observation and corresponding plan, original raw human text.
        /// - Output: freshly verified manual metadata capture or absence.
        /// - What: actual bounded authored recheck, not a reused earlier Capture.
        /// - Dependencies: explicit manual capture path.
        func current(_ pair: (OwnerGate.AuthoredObservation, TaskGuidanceCardPlan.Plan),
                     prompt: String) -> Shortlist.Capture? {
            // best-effort: a changed/retired synthetic latest human supplies no advisory metadata.
            return try? Shortlist.captureManual(authored: pair.0, scope: pair.0.pending.scope,
                rawPrompt: prompt, plan: pair.1, bridge: bridge)
        }
    }

    @Test("Same repair profile distinguishes actual two tasks by exact source/version/stack; no body or install")
    func taskSpecific() throws {
        let f = try Fixture()
        let cursor = try f.guide("cursor", title: "Cursor pagination", stack: "swift")
        let socket = try f.guide("socket", title: "Socket timeout", stack: "swift")
        _ = try f.guide("generic", title: "Regression test error handling", stack: "swift")
        _ = try f.guide("other-stack", title: "Cursor pagination", stack: "rust")
        let firstPrompt = "Fix Swift cursor pagination"
        let secondPrompt = "Fix Swift socket timeout"
        let first = try f.authored(chat: "first", prompt: firstPrompt)
        let second = try f.authored(chat: "second", prompt: secondPrompt)
        #expect(first.1.receipt.recommendation.recommendedProfile == .repair)
        #expect(second.1.receipt.recommendation.recommendedProfile == .repair)
        #expect(first.1.receipt.recommendation.catalogHint == second.1.receipt.recommendation.catalogHint)
        let sql = try #require(f.database.db)
        try readOnly(sql) {
            for (pair, prompt, expected, id) in [(first, firstPrompt, cursor, "cursor"), (second, secondPrompt, socket, "socket")] {
                let capture = try #require(f.current(pair, prompt: prompt))
                let value = try Shortlist.prepare(capture, database: f.database, current: { f.current(pair, prompt: prompt) })
                let prepared = try #require(value)
                let published = try Shortlist.metadataForPublication(prepared, database: f.database,
                    current: { f.current(pair, prompt: prompt) })
                let hits = try #require(published)
                #expect(hits.map(\.edition.editionID) == [expected.editionID])
                let hit = try #require(hits.first)
                #expect(hit.edition.guideID == id && hit.edition.versionLabel == "v1")
                #expect(hit.edition.sourceLocator == "fixture/" + id + ".md" && hit.edition.sourceRevision == "rev-v1")
                #expect(hit.edition.bodySHA256 == VersionedSkillCatalogIdentity.digest(Data("SYNTHETIC_BODY_DO_NOT_READ \(id)".utf8)))
                #expect(hit.exactDeclaredStack == "swift" && hit.matchedTopics.count == 2)
                #expect(hit.title?.contains("SYNTHETIC_BODY_DO_NOT_READ") != true)
            }
        }
    }

    @Test("Different raw prompt, unknown stack, newer physical row or foreign database cannot revive manual search")
    func revocation() throws {
        let f = try Fixture()
        _ = try f.guide("cursor", title: "Cursor pagination", stack: "swift")
        let prompt = "Fix Swift cursor pagination"
        let pair = try f.authored(chat: "first", prompt: prompt)
        let missingStack = try f.authored(chat: "no-stack", prompt: prompt, stack: nil)
        #expect(f.current(missingStack, prompt: prompt) == nil)
        #expect(f.current(pair, prompt: "Fix Swift socket timeout") == nil)
        let capture = try #require(f.current(pair, prompt: prompt))
        let value = try Shortlist.prepare(capture, database: f.database, current: { f.current(pair, prompt: prompt) })
        let prepared = try #require(value)
        let foreign = DatabaseManager.createInMemory()
        #expect(try Shortlist.metadataForPublication(prepared, database: foreign,
            current: { f.current(pair, prompt: prompt) }) == nil)
        let next = Message(role: .user, content: "A newer request",
            parts: MessagePartsBuilder.displayParts(text: "A newer request", images: []))
        var callbacks = 0
        var appended = false
        let late = try Shortlist.metadataForPublication(prepared, database: f.database, current: {
            callbacks += 1
            if callbacks == 2 { appended = f.bridge.saveMessageReportingFailure(next, sessionId: "first") }
            // Deliberately return the old exact value after a reentrant write.
            return capture
        })
        #expect(callbacks == 2 && appended && late == nil)
        #expect(f.current(pair, prompt: prompt) == nil)
        #expect(try Shortlist.metadataForPublication(prepared, database: f.database,
            current: { f.current(pair, prompt: prompt) }) == nil)
        #expect(f.phases.turn(for: "first") == nil)
    }

    @Test("Digest-only bounded recheck preserves the actual text mirror, rejects canonical alias and changed mirror")
    func digestObservation() throws {
        let f = try Fixture()
        let prompt = "Fix Swift cursor pagination e\u{0301}"
        let pair = try f.authored(chat: "digest", prompt: prompt)
        let pending = pair.0.pending
        let scope = pending.scope
        let userID = try #require(String(data: pending.human.rowID, encoding: .utf8))
        let observed = try f.database.readTaskGuidanceLatestHuman(owner: scope.storedOwner,
            expectedStorage: scope.storage, userID: userID, authoredPromptSHA256: pending.human.promptSHA256)
        #expect(OwnerGate.observePersistedHuman(pending, scope: scope, observation: observed) == pair.0)
        let different = VersionedSkillCatalogIdentity.digest(Data("Fix Swift cursor pagination é".utf8))
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try f.database.readTaskGuidanceLatestHuman(owner: scope.storedOwner,
                expectedStorage: scope.storage, userID: userID, authoredPromptSHA256: different)
        }
        let sql = try #require(f.database.db)
        try sql.run("UPDATE message_parts SET content=? WHERE message_id=?", "different mirror", userID)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try f.database.readTaskGuidanceLatestHuman(owner: scope.storedOwner,
                expectedStorage: scope.storage, userID: userID, authoredPromptSHA256: pending.human.promptSHA256)
        }
    }

    /// - Input: private SQLite connection and read-only operation.
    /// - Output: none; assertions enforce no body/notice/personal note/verification reads.
    /// - What: real authorizer and query_only, no fake text test.
    /// - Dependencies: SQLite C API on synthetic in-memory database.
    private func readOnly(_ sql: Connection, _ work: () throws -> Void) throws {
        try sql.execute("PRAGMA query_only=ON")
        let before = sql.totalChanges
        let status = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table else { return SQLITE_OK }
            let name = String(cString: table), field = column.map { String(cString: $0) }
            if name == "versioned_skill_body" && field == "markdown_utf8" { return SQLITE_DENY }
            if name == "versioned_skill_edition" && field == "license_notice" { return SQLITE_DENY }
            if ["personal_skill_note", "versioned_skill_reference_note", "versioned_skill_reference_head",
                "versioned_skill_verification"].contains(name) { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer {
            _ = sqlite3_set_authorizer(sql.handle, nil, nil)
            try? sql.execute("PRAGMA query_only=OFF") // best-effort: private fixture teardown.
        }
        try work()
        #expect(sql.totalChanges == before)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }
}
