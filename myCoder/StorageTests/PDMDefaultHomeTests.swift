import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("ProjectDatabaseManager default home under tests")
struct PDMDefaultHomeTests {
    @Test("pool key grounded in isolated test home")
    func defaultHomeIsolated() throws {
        let dir = try TestDatabaseScratch.directory("pdm-default-home")
        defer { TestDatabaseScratch.cleanup(dir) }
        let m = try ProjectDatabaseManager.manager(forProjectPath: dir.path)
        #expect(m.databaseFileURL.path.hasPrefix(ProjectDatabaseManager.defaultHomeDirectory.path))
        #expect(!m.databaseFileURL.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path))
    }
}
