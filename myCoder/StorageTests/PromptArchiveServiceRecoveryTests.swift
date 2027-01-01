import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage

@Suite("Prompt archive retry reports the recovered owned SQLite state")
struct PromptArchiveServiceRecoveryTests {
    @Test("A physical import failure rolls back; a successful retry cannot keep the old error or omit the recovered metadata")
    func retryClearsPreviousImportFailure() throws {
        try #require(TestRunDetector.isRunningTests)
        let owner = DatabaseManager.createInMemory()
        let other = DatabaseManager.createInMemory()
        try #require(owner.isInMemory && other.isInMemory)
        let ownSQL = try #require(owner.db)
        let otherSQL = try #require(other.db)
        let service = PromptArchiveService(database: owner)
        let expected = try PromptArchiveBundle.load()
        try #require(expected.fragments.count > 2)
        #expect(service.hasExplicitDatabaseOwner(owner))
        #expect(!service.hasExplicitDatabaseOwner(other))
        #expect(!service.isReady && service.statusDetail == "not imported yet")
        #expect(service.status()["ready"] as? Bool == false)
        #expect(try PromptArchiveStore.fragmentCount(ownSQL) == 0)
        #expect(try PromptArchiveStore.fragmentCount(otherSQL) == 0)
        // Refuse the third actual INSERT in this test's owned in-memory SQLite.
        // The preceding writes must roll back. No file, global DB or account is used.
        try ownSQL.execute("""
            CREATE TRIGGER fixture_archive_import_retry BEFORE INSERT ON prompt_fragment
            WHEN (SELECT COUNT(*) FROM prompt_fragment) >= 2
            BEGIN SELECT RAISE(ABORT, 'synthetic archive retry fault'); END;
            """)
        service.preloadIfNeeded()
        let failure = service.status()
        #expect(!service.isReady)
        #expect(service.statusDetail.hasPrefix("unavailable: "))
        #expect(failure["ready"] as? Bool == false)
        #expect((failure["detail"] as? String)?.contains("synthetic archive retry fault") == true)
        #expect(failure["fragments"] == nil && failure["commit"] == nil && failure["license"] == nil)
        #expect(try PromptArchiveStore.fragmentCount(ownSQL) == 0)
        #expect(try PromptArchiveStore.meta(ownSQL) == nil)
        #expect(try PromptArchiveStore.fragmentCount(otherSQL) == 0)

        // Remove only the injected SQLite trigger, then use the normal lazy
        // selection path of the same service and the same exact database.
        try ownSQL.execute("DROP TRIGGER fixture_archive_import_retry")
        let selectedID = "system-prompt-act-when-ready"
        let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "synthetic", isGeneral: false, tools: [.readFile])
        let selection = try #require(service.selection(decision: decision, message: "Fixture", isContinuation: false,
                                                       isGoalTurn: false, plannerPicks: [selectedID]))
        #expect(selection.fragments.map(\.id) == [selectedID])
        let selected = try #require(selection.fragments.first)
        #expect(PromptArchiveReview.isAllowed(id: selectedID, fragment: selected))
        let recovered = service.status()
        #expect(service.isReady && service.statusDetail == "ready")
        #expect(recovered["ready"] as? Bool == true)
        #expect(recovered["detail"] as? String == service.statusDetail)
        #expect(recovered["fragments"] as? Int == expected.fragments.count)
        #expect(recovered["commit"] as? String == String(expected.manifest.commit.prefix(12)))
        #expect(recovered["license"] as? String == expected.manifest.license)
        #expect(try PromptArchiveStore.fragmentCount(ownSQL) == expected.fragments.count)
        #expect(try PromptArchiveStore.meta(ownSQL)?.bundleSHA256 == expected.manifest.jsonlSHA256)
        #expect(try PromptArchiveStore.fragmentCount(otherSQL) == 0)
        #expect(try PromptArchiveStore.meta(otherSQL) == nil)

        // Opening the archive again is read-only after successful recovery.
        let writes = ownSQL.totalChanges
        service.preloadIfNeeded()
        #expect(service.status()["detail"] as? String == "ready")
        #expect(ownSQL.totalChanges == writes)
    }
}
