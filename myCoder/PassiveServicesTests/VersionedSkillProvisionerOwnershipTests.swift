import Foundation
import SQLite
import Testing
@testable import MyCoderServices
@testable import MyCoderStorage
import MyCoderTestSupport

@MainActor
@Suite("Reviewed local skill library workspace ownership")
struct VersionedSkillProvisionerOwnershipTests {
    @Test("Sibling windows share one provisioner, independent environments do not, construction imports nothing")
    func ownedByInjectedWorkspace() throws {
        let database = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-skill-provisioner"))
        let scratch = try OwnedPassiveFixtureDirectory.make()
        defer { scratch.remove() }
        // Independent account state; neither model persistence nor LSP profile is under test.
        func memoryAccount() -> AppProviderAccountScope {
            AppProviderAccountScope(internalModels: InternalModelStore(inMemory: []))
        }
        let workspace = WorkspaceSharedServices(lsp: LSPManager(homeDirectory: scratch.root))
        let first = AppEnvironment(expectedTaskDatabase: bridge, providerAccount: memoryAccount(),
                                   workspaceServices: workspace, requestDiagnostics: .disabled)
        let sibling = AppEnvironment(expectedTaskDatabase: bridge, providerAccount: memoryAccount(),
                                     workspaceServices: workspace, requestDiagnostics: .disabled)
        let independent = AppEnvironment(expectedTaskDatabase: bridge, providerAccount: memoryAccount(), workspaceHomeDirectory: scratch.root, requestDiagnostics: .disabled)
        #expect(first.skillLibraryProvisioner === workspace.skillLibraryProvisioner)
        #expect(first.skillLibraryProvisioner === sibling.skillLibraryProvisioner)
        #expect(first.skillLibraryProvisioner !== independent.skillLibraryProvisioner)
        let sql = try #require(database.db)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 0)
    }
}
