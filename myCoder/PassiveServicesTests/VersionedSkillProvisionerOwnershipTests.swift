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
        let defaults = TestDefaults("skill-provisioner-owner")
        defer { defaults.removeDomain() }
        let workspace = WorkspaceSharedServices()
        let first = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                   workspaceServices: workspace)
        let sibling = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                     workspaceServices: workspace)
        let independent = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge)
        #expect(first.skillLibraryProvisioner === workspace.skillLibraryProvisioner)
        #expect(first.skillLibraryProvisioner === sibling.skillLibraryProvisioner)
        #expect(first.skillLibraryProvisioner !== independent.skillLibraryProvisioner)
        let sql = try #require(database.db)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 0)
    }
}
