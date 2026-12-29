import Foundation
import Testing
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

@MainActor
@Suite("App environment draft database routing")
struct DefaultWorkspaceDraftOwnershipTests {
    @Test("Standalone and foreign-workspace fallback use only the environment's injected bridge")
    func exactEnvironmentFallback() async throws {
        let a = DatabaseManager.createInMemory()
        let b = DatabaseManager.createInMemory()
        let sharedID = "same-environment-chat"
        let homeA = URL(fileURLWithPath: "/synthetic-environment-drafts-a")
        let homeB = URL(fileURLWithPath: "/synthetic-environment-drafts-b")
        try a.insertSession(id: sharedID, projectId: homeA.path, title: "A", directory: homeA.path)
        try b.insertSession(id: sharedID, projectId: homeB.path, title: "B", directory: homeB.path)
        try a.setSessionDraft(sessionId: sharedID, text: "A", attachmentsJSON: "attachment A")
        try b.setSessionDraft(sessionId: sharedID, text: "B", attachmentsJSON: "attachment B")
        let defaults = TestDefaults("environment-draft-route")
        defer { defaults.removeDomain() }
        let bridgeA = DatabaseBridge(db: a, projectHomeDirectory: homeA)
        let bridgeB = DatabaseBridge(db: b, projectHomeDirectory: homeB)
        let workspaceA = WorkspaceSharedServices(database: a)
        let first = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridgeA,
                                   workspaceServices: workspaceA)
        let foreign = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridgeB,
                                     workspaceServices: workspaceA)
        let standalone = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridgeA)
        let legacyUnbound = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridgeB,
                                           workspaceServices: WorkspaceSharedServices())
        #expect(first.drafts.hasExplicitDatabaseOwner(a))
        #expect(standalone.drafts.hasExplicitDatabaseOwner(a))
        #expect(first.drafts !== standalone.drafts)
        #expect(foreign.drafts.hasExplicitDatabaseOwner(b))
        #expect(legacyUnbound.drafts.hasExplicitDatabaseOwner(b))
        #expect(foreign.drafts !== first.drafts)

        let committed = try await foreign.drafts.replaceText(sessionID: sharedID, text: "new B")
        #expect(committed.attachmentsJSON == "attachment B")
        #expect(try a.getSessionDraft(sessionId: sharedID).text == "A")
        #expect(legacyUnbound.drafts.load(sessionID: sharedID)?.text == "new B")
        let standaloneCommit = try await standalone.drafts.replaceText(sessionID: sharedID, text: "new A")
        #expect(standaloneCommit.attachmentsJSON == "attachment A")
        #expect(try b.getSessionDraft(sessionId: sharedID).text == "new B")
    }
}
