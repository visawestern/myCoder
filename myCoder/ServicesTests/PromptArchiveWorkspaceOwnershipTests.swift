import Foundation
import Testing
import SQLite
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderServices

@MainActor
@Suite("Prompt archive respects injected workspace database")
struct PromptArchiveWorkspaceOwnershipTests {
    @Test("Actual workspace archive imports and selects only through its isolated database")
    func exactWorkspaceDatabase() throws {
        let owned = DatabaseManager.createInMemory()
        let other = DatabaseManager.createInMemory()
        let ownSQL = try #require(owned.db)
        let otherSQL = try #require(other.db)
        try #require(owned.isInMemory && other.isInMemory)
        #expect(try PromptArchiveStore.fragmentCount(ownSQL) == 0)
        #expect(try PromptArchiveStore.fragmentCount(otherSQL) == 0)
        let defaults = TestDefaults("archive-exact-workspace-owner")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("archive-owner-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let bridge = DatabaseBridge(db: owned, projectHomeDirectory: home)
        let matching = WorkspaceSharedServices(database: owned)
        let foreign = WorkspaceSharedServices(database: other)
        let expected = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
            workspaceServices: matching)
        #expect(expected.promptArchive === matching.promptArchive)
        let mismatch = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
            workspaceServices: foreign)
        let service = mismatch.promptArchive
        let unrelated = foreign.promptArchive
        #expect(service !== unrelated && service.hasExplicitDatabaseOwner(owned))
        #expect(!service.hasExplicitDatabaseOwner(other) && !unrelated.hasExplicitDatabaseOwner(owned))
        #expect(!service.isReady && !unrelated.isReady)
        let id = "system-prompt-act-when-ready"
        let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "fixture", isGeneral: false, tools: [.readFile])
        let selection = try #require(service.selection(decision: decision, message: "Fixture",
            isContinuation: false, isGoalTurn: false, plannerPicks: [id]))
        #expect(selection.fragments.map(\.id) == [id])
        let selected = try #require(selection.fragments.first)
        #expect(PromptArchiveReview.isAllowed(id: id, fragment: selected))
        let ownCount = try PromptArchiveStore.fragmentCount(ownSQL)
        #expect(ownCount > 0 && service.status()["fragments"] as? Int == ownCount)
        #expect(!unrelated.isReady)
        #expect(try PromptArchiveStore.fragmentCount(otherSQL) == 0)
        // After a local mutation, this workspace must fail closed against its own
        // stored edition, not read a valid edition from the unrelated/global DB.
        try ownSQL.run("UPDATE prompt_fragment SET body=? WHERE id=?", "SYNTHETIC_WRONG_ARCHIVE_BODY", id)
        let stale = try #require(service.selection(decision: decision, message: "Fixture",
            isContinuation: false, isGoalTurn: false, plannerPicks: [id]))
        #expect(stale.fragments.isEmpty && stale.omitted.contains(id))
        #expect(try PromptArchiveStore.fragmentCount(otherSQL) == 0)
        #expect(!unrelated.isReady)
    }
}
