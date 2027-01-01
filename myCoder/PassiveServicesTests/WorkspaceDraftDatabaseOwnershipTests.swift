import Foundation
import Testing
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

@MainActor
@Suite("Explicit workspace draft database ownership")
struct WorkspaceDraftDatabaseOwnershipTests {
    @Test("Sibling writers share their database, foreign identical IDs retain their own attachment data")
    func isolatedWorkspaceDraftWriters() async throws {
        let a = DatabaseManager.createInMemory()
        let b = DatabaseManager.createInMemory()
        let sharedID = "same-synthetic-chat"
        let homeA = URL(fileURLWithPath: "/synthetic-drafts-a")
        let homeB = URL(fileURLWithPath: "/synthetic-drafts-b")
        try a.insertSession(id: sharedID, projectId: homeA.path, title: "A", directory: homeA.path)
        try b.insertSession(id: sharedID, projectId: homeB.path, title: "B", directory: homeB.path)
        try a.setSessionDraft(sessionId: sharedID, text: "old A", attachmentsJSON: "attachments A")
        try b.setSessionDraft(sessionId: sharedID, text: "old B", attachmentsJSON: "attachments B")
        let scratch = try OwnedPassiveFixtureDirectory.make()
        defer { scratch.remove() }
        // Independent account state; neither model persistence nor LSP profile is under test.
        func memoryAccount() -> AppProviderAccountScope {
            AppProviderAccountScope(internalModels: InternalModelStore(inMemory: []))
        }
        let bridgeA = DatabaseBridge(db: a, projectHomeDirectory: homeA)
        let bridgeB = DatabaseBridge(db: b, projectHomeDirectory: homeB)
        let workspaceA = WorkspaceSharedServices(database: a, lsp: LSPManager(homeDirectory: scratch.root))
        let workspaceB = WorkspaceSharedServices(database: b, lsp: LSPManager(homeDirectory: scratch.root))
        let first = AppEnvironment(expectedTaskDatabase: bridgeA, providerAccount: memoryAccount(),
                                   workspaceServices: workspaceA, requestDiagnostics: .disabled)
        let sibling = AppEnvironment(expectedTaskDatabase: bridgeA, providerAccount: memoryAccount(),
                                     workspaceServices: workspaceA, requestDiagnostics: .disabled)
        let foreign = AppEnvironment(expectedTaskDatabase: bridgeB, providerAccount: memoryAccount(),
                                     workspaceServices: workspaceB, requestDiagnostics: .disabled)
        #expect(first.drafts === sibling.drafts)
        #expect(first.drafts !== foreign.drafts)
        #expect(first.drafts.hasExplicitDatabaseOwner(a))
        #expect(!first.drafts.hasExplicitDatabaseOwner(b))
        #expect(foreign.drafts.hasExplicitDatabaseOwner(b))
        #expect(first.drafts.load(sessionID: sharedID)?.text == "old A")
        #expect(foreign.drafts.load(sessionID: sharedID)?.text == "old B")

        let editedA = try await first.drafts.replaceText(sessionID: sharedID, text: "new A")
        #expect(editedA.text == "new A")
        #expect(editedA.attachmentsJSON == "attachments A")
        #expect(sibling.drafts.load(sessionID: sharedID) == editedA)
        #expect(try b.getSessionDraft(sessionId: sharedID).text == "old B")
        let editedB = try await foreign.drafts.replaceText(sessionID: sharedID, text: "new B")
        #expect(editedB.attachmentsJSON == "attachments B")
        let readA = try a.getSessionDraft(sessionId: sharedID)
        let readB = try b.getSessionDraft(sessionId: sharedID)
        #expect(readA.text == "new A")
        #expect(readA.attachmentsJSON == "attachments A")
        #expect(readB.text == "new B")
        #expect(readB.attachmentsJSON == "attachments B")
    }
}
