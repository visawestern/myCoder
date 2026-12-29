import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Task guidance metadata shortlist remains separate from prompt and authority")
struct TaskGuidanceMetadataShortlistTests {
    private typealias Shortlist = TaskGuidanceMetadataShortlist
    private typealias Owner = TaskGuidanceProfileSelection.ContinuationOwner

    @Test("Conversation and software task without confirmed stack do not produce a search capture")
    func noUnscopedSearch() throws {
        let db = DatabaseManager.createInMemory()
        let owner = makeOwner()
        #expect(try capture("Hello, let's talk.", stack: nil, owner: owner, db: db) == nil)
        #expect(try capture("Fix the Swift API bug", stack: nil, owner: owner, db: db) == nil)
    }

    @Test("Actual metadata only matches confirmed stack and fixed task vocabulary under SQLite read-only gate")
    func boundedMetadataOnly() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        for index in 0..<7 { _ = try add(db, generation, id: "fixture-swift-\(index)", stack: "swift") }
        _ = try add(db, generation, id: "fixture-other-stack", stack: "rust")
        let owner = makeOwner()
        let candidate = try capture("Fix the Swift API bug", stack: "swift", owner: owner, db: db)
        let captured = try #require(candidate)
        let result = try readOnly(sql) {
            try Shortlist.prepare(captured, database: db, current: { captured })
        }
        let prepared = try #require(result)
        let published = try readOnly(sql) {
            try Shortlist.metadataForPublication(prepared, database: db, current: { captured })
        }
        let suggestions = try #require(published)
        #expect(suggestions.count == 5)
        #expect(suggestions.allSatisfy { $0.edition.guideID.hasPrefix("fixture-swift-") })
        #expect(suggestions.allSatisfy { $0.exactDeclaredStack == "swift" && $0.matchedTopics.count >= 2 })
        #expect(suggestions.allSatisfy { $0.edition.sourceOrigin == "synthetic"
            && $0.edition.versionLabel == "v1" && $0.edition.bodySHA256.utf8.count == 64 })
        #expect(suggestions.allSatisfy { $0.title == "Regression test error handling" })
        // The hostile synthetic body and summary are not returned as prompt text.
        #expect(suggestions.allSatisfy { $0.title?.contains("UNTRUSTED_BODY") != true })
    }

    @Test("Foreign database, changed current request and A-B-A visit reject preparation and publication")
    func ownerRevocation() throws {
        let db = DatabaseManager.createInMemory()
        let other = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        _ = try add(db, generation, id: "fixture", stack: "swift")
        let owner = makeOwner()
        let original = try #require(try capture("Fix the Swift API bug", stack: "swift", owner: owner, db: db))
        let staleCapture = try #require(try capture("Fix a different Swift bug", stack: "swift", owner: owner, db: db))
        let returnedOwner = makeOwner(previous: owner, visit: UUID())
        let returned = try #require(try capture("Fix the Swift API bug", stack: "swift", owner: returnedOwner, db: db))
        let sameOwner = try Shortlist.prepare(original, database: db, current: { original })
        let prepared = try #require(sameOwner)
        #expect(try Shortlist.prepare(original, database: other, current: { original }) == nil)
        #expect(try Shortlist.prepare(original, database: db, current: { staleCapture }) == nil)
        #expect(try Shortlist.prepare(original, database: db, current: { returned }) == nil)
        #expect(try Shortlist.metadataForPublication(prepared, database: db, current: { staleCapture }) == nil)
        #expect(try Shortlist.metadataForPublication(prepared, database: db, current: { returned }) == nil)
        #expect(try Shortlist.metadataForPublication(prepared, database: other, current: { original }) == nil)
        // Simulate a visit change between metadata work and its publication.
        var observations = 0
        #expect(try Shortlist.prepare(original, database: db, current: {
            observations += 1
            return observations == 1 ? original : returned
        }) == nil)
    }

    @Test("Shelf hide/restore and new catalogue revision revoke an already prepared shortlist")
    func shelfRevisionRevocation() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        _ = try add(db, generation, id: "fixture-a", stack: "swift")
        _ = try add(db, generation, id: "fixture-b", stack: "swift")
        let owner = makeOwner()
        let original = try #require(try capture("Fix the Swift API bug", stack: "swift", owner: owner, db: db))
        let prepared = try #require(try Shortlist.prepare(original, database: db, current: { original }))
        let visible = try #require(try Shortlist.metadataForPublication(prepared, database: db, current: { original }))
        let first = try #require(visible.first?.edition.editionID)
        try visibility(db, generation, id: first, hidden: true)
        #expect(try Shortlist.metadataForPublication(prepared, database: db, current: { original }) == nil)
        let afterHide = try #require(try Shortlist.prepare(original, database: db, current: { original }))
        let hidden = try #require(try Shortlist.metadataForPublication(afterHide, database: db, current: { original }))
        #expect(!hidden.contains { $0.edition.editionID == first })
        try visibility(db, generation, id: first, hidden: false)
        #expect(try Shortlist.metadataForPublication(prepared, database: db, current: { original }) == nil)
        #expect(try Shortlist.metadataForPublication(afterHide, database: db, current: { original }) == nil)
        let restored = try #require(try Shortlist.prepare(original, database: db, current: { original }))
        _ = try add(db, generation, id: "fixture-new", stack: "swift")
        #expect(try Shortlist.metadataForPublication(restored, database: db, current: { original }) == nil)
        #expect(try Shortlist.prepare(original, database: db, current: { original }) == nil)
    }

    @Test("A late exact-owner callback that hides or restores a shelf cannot publish the old page",
          arguments: [false, true])
    func lateCallbackShelfMutationRevokes(restore: Bool) throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let target = try add(db, generation, id: "fixture-a", stack: "swift")
        _ = try add(db, generation, id: "fixture-b", stack: "swift")
        let capturedValue = try capture("Fix the Swift API bug", stack: "swift", owner: makeOwner(), db: db)
        let captured = try #require(capturedValue)
        var observations = 0
        var mutated = false

        // Return the same exact owner even when the last observation mutates
        // the shelf. Owner equality alone does not establish its freshness.
        @MainActor func currentWithLateMutation() -> Shortlist.Capture? {
            observations += 1
            if observations == 2 {
                do {
                    try visibility(db, generation, id: target.editionID, hidden: true)
                    if restore { try visibility(db, generation, id: target.editionID, hidden: false) }
                    mutated = true
                } catch {
                    Issue.record("Synthetic late shelf mutation failed")
                }
            }
            return captured
        }

        let stalePreparation = try Shortlist.prepare(captured, database: db, current: { currentWithLateMutation() })
        #expect(observations == 2)
        #expect(mutated)
        #expect(stalePreparation == nil)
        if !restore { try visibility(db, generation, id: target.editionID, hidden: false) }

        let freshValue = try Shortlist.prepare(captured, database: db, current: { captured })
        let fresh = try #require(freshValue)
        let visible = try Shortlist.metadataForPublication(fresh, database: db, current: { captured })
        let previous = try #require(visible)
        #expect(previous.contains { $0.edition.editionID == target.editionID })
        observations = 0
        mutated = false
        let stalePublication = try Shortlist.metadataForPublication(
            fresh, database: db, current: { currentWithLateMutation() })
        #expect(observations == 2)
        #expect(mutated)
        #expect(stalePublication == nil)
        #expect(try Shortlist.metadataForPublication(fresh, database: db, current: { captured }) == nil)
    }

    private func makeOwner(previous: Owner? = nil, visit: UUID = UUID()) -> Owner {
        .init(sceneID: previous?.sceneID ?? UUID(), sceneVisit: visit,
              feedVisit: previous?.feedVisit ?? UUID(), databaseVisit: previous?.databaseVisit ?? UUID(),
              sessionID: Data("synthetic-chat".utf8), projectRoot: Data("/synthetic-project".utf8),
              taskID: previous?.taskID ?? UUID())
    }

    private func capture(_ prompt: String, stack: String?, owner: Owner,
                         db: DatabaseManager) throws -> Shortlist.Capture? {
        let generation = try #require(db.startupReadReceipt)
        let observed = try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation)
        let revision = try #require(observed)
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build, taskOwner: owner,
            context: .init(scope: .existingChange, stage: .implementAtom), verifiedStack: stack)
        return .init(guidance: plan.receipt, generation: generation, catalogRevision: revision,
                     databaseIdentity: ObjectIdentifier(db))
    }

    private func add(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                     id: String, stack: String) throws -> VersionedSkillImportReceipt {
        let text = Data("UNTRUSTED_BODY synthetic marker \(id)".utf8)
        let request = VersionedSkillImportEdition(guideID: id, versionLabel: "v1", sourceOrigin: "synthetic",
            sourceLocator: "fixture/" + id + ".md", sourceRevision: "rev-v1", licenseID: "MIT", licenseNotice: "Synthetic only",
            name: "Regression test error handling", summary: "UNTRUSTED_BODY regression test error handling",
            category: "synthetic", tags: ["regression", "test", "error"], stack: [stack], declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: text, expectedSHA256: VersionedSkillCatalogIdentity.digest(text)), head: .ifAbsent)
        let results = try db.importReviewedSkillEditions([request], expectedGeneration: generation)
        return try #require(results.first)
    }

    private func visibility(_ db: DatabaseManager, _ generation: DatabaseStartupReadReceipt,
                            id: Int64, hidden: Bool) throws {
        let query = try #require(VersionedSkillSearchQuery(text: "", shelfVisibility: hidden ? .visible : .hidden, limit: 8))
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        let hit = try #require(page.hits.first { $0.editionID == id })
        try db.setVersionedSkillHiddenInShelf(hidden, selected: hit, page: page)
    }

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
        let result = try operation()
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        return result
    }
}
