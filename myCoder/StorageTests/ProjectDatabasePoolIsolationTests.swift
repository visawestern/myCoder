import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Project database pool ownership")
struct ProjectDatabasePoolIsolationTests {
    private struct Fixture {
        let root: URL
        let project: URL
        let firstHome: URL
        let secondHome: URL

        init() throws {
            let root = try TestDatabaseScratch.directory("project-pool")
            self.root = root
            project = root.appendingPathComponent("project", isDirectory: true)
            firstHome = root.appendingPathComponent("first-home", isDirectory: true)
            secondHome = root.appendingPathComponent("second-home", isDirectory: true)
            do {
                for directory in [project, firstHome, secondHome] {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                }
            } catch {
                TestDatabaseScratch.cleanup(root)
                throw error
            }
        }

        func cleanup() {
            ProjectDatabaseManager.evictProject(projectPath: project.path)
            TestDatabaseScratch.cleanup(root)
        }
    }

    @Test("The same project in two homes keeps separate SQLite records on reopen")
    func sameProjectDifferentHomes() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let path = fixture.project.path
        let first = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.firstHome)
        let second = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.secondHome)
        #expect(ObjectIdentifier(first) != ObjectIdentifier(second))
        #expect(first.databaseFileURL != second.databaseFileURL)
        try first.insertSession(id: "shared-id", title: "first", directory: path)
        #expect(try second.getAllSessions().isEmpty)
        try second.insertSession(id: "shared-id", title: "second", directory: path)
        #expect(try first.getAllSessions().map(\.title) == ["first"])

        ProjectDatabaseManager.evictProject(projectPath: path)
        #expect(!ProjectDatabaseManager.isPooled(projectPath: path))
        let reopenedFirst = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.firstHome)
        let reopenedSecond = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.secondHome)
        #expect(ObjectIdentifier(reopenedFirst) != ObjectIdentifier(first))
        #expect(ObjectIdentifier(reopenedSecond) != ObjectIdentifier(second))
        #expect(try reopenedFirst.getAllSessions().map(\.title) == ["first"])
        #expect(try reopenedSecond.getAllSessions().map(\.title) == ["second"])
    }

    @Test("Aliases for the same project and home reuse its entry from the first open")
    func aliasReusesPoolEntry() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let homeAlias = fixture.root.appendingPathComponent("home link", isDirectory: true)
        let projectAlias = fixture.root.appendingPathComponent("project link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: homeAlias, withDestinationURL: fixture.firstHome)
        try FileManager.default.createSymbolicLink(at: projectAlias, withDestinationURL: fixture.project)
        let original = try ProjectDatabaseManager.manager(forProjectPath: projectAlias.path, homeDirectory: homeAlias)
        let throughRealPath = try ProjectDatabaseManager.manager(forProjectPath: fixture.project.path,
                                                                 homeDirectory: fixture.firstHome)
        #expect(ObjectIdentifier(original) == ObjectIdentifier(throughRealPath))
    }

    @Test("Scoped eviction reopens only the selected owner and leaves other projects intact")
    func scopedEvictionOnlyDiscardsOneOwner() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let path = fixture.project.path
        let otherProject = fixture.root.appendingPathComponent("other-project", isDirectory: true)
        try FileManager.default.createDirectory(at: otherProject, withIntermediateDirectories: true)
        defer { ProjectDatabaseManager.evictProject(projectPath: otherProject.path) }
        let first = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.firstHome)
        let second = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.secondHome)
        let other = try ProjectDatabaseManager.manager(forProjectPath: otherProject.path, homeDirectory: fixture.firstHome)
        try first.insertSession(id: "new-attempt", title: "persisted", directory: path)

        ProjectDatabaseManager.evictProject(projectPath: path, homeDirectory: fixture.firstHome)
        #expect(!ProjectDatabaseManager.isPooled(projectPath: path, homeDirectory: fixture.firstHome))
        #expect(ProjectDatabaseManager.isPooled(projectPath: path, homeDirectory: fixture.secondHome))
        let reopened = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.firstHome)
        #expect(ObjectIdentifier(reopened) != ObjectIdentifier(first))
        #expect(try reopened.getAllSessions().map(\.title) == ["persisted"])
        let retainedSecond = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.secondHome)
        let retainedOther = try ProjectDatabaseManager.manager(forProjectPath: otherProject.path, homeDirectory: fixture.firstHome)
        #expect(ObjectIdentifier(retainedSecond) == ObjectIdentifier(second))
        #expect(ObjectIdentifier(retainedOther) == ObjectIdentifier(other))

        ProjectDatabaseManager.evictProject(projectPath: path)
        #expect(!ProjectDatabaseManager.isPooled(projectPath: path, homeDirectory: fixture.firstHome))
        #expect(!ProjectDatabaseManager.isPooled(projectPath: path, homeDirectory: fixture.secondHome))
        #expect(ProjectDatabaseManager.isPooled(projectPath: otherProject.path, homeDirectory: fixture.firstHome))
    }

    @Test("Restore invalidation uses only the requested owner even if no backup exists")
    func missingRestoreLeavesOtherOwnerPooled() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let path = fixture.project.path
        let first = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.firstHome)
        let second = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.secondHome)

        #expect(try ProjectOpenIntegrity.restoreLatestBackup(projectPath: path, homeDirectory: fixture.firstHome) == nil)
        let reopenedFirst = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.firstHome)
        let retainedSecond = try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: fixture.secondHome)
        #expect(ObjectIdentifier(reopenedFirst) != ObjectIdentifier(first))
        #expect(ObjectIdentifier(retainedSecond) == ObjectIdentifier(second))
    }
}
