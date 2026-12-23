import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("myCoder paths")
struct MyCoderPathsTests {

    @Test func appDirNameIsMycoder() {
        #expect(MyCoderPaths.appDirName == ".mycoder")
    }

    @Test func bundlePrefixIsMycoder() {
        #expect(MyCoderPaths.bundlePrefix == "com.mycoder")
    }

    @Test func registryPathUsesMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        let url = MyCoderPaths.registryURL(homeDirectory: home)
        #expect(url.path == "/tmp/fake-home/.mycoder/projects.json")
    }

    @Test func legacyRegistryPathUsesMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        let url = MyCoderPaths.registryURL(homeDirectory: home)
        #expect(url.path == "/tmp/fake-home/.mycoder/projects.json")
    }

    @Test func databaseURLUsesMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        let url = ProjectDatabaseManager.resolveDatabaseURL(
            projectPath: "/p/x", homeDirectory: home, attemptCreate: { _ in true })
        // Директива 2026-11-14: БАЗА ОДНА — никакого per-project project.db.
        #expect(url.path == "/tmp/fake-home/.mycoder/mycoder.db")
        let readOnly = ProjectDatabaseManager.resolveDatabaseURL(
            projectPath: "/p/x", homeDirectory: home, attemptCreate: { _ in false })
        #expect(readOnly.path == "/tmp/fake-home/.mycoder/mycoder.db")
    }

    @Test func homeDataSubdirsUseMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        #expect(MyCoderPaths.deletedBackupsDir(homeDirectory: home).path == "/tmp/fake-home/.mycoder/deleted-backups")
        #expect(MyCoderPaths.logsDir(homeDirectory: home).path == "/tmp/fake-home/.mycoder/logs")
    }

    @Test func appDataComponentRecognition() {
        #expect(MyCoderPaths.isAppDataPathComponent(".mycoder") == true)
        #expect(MyCoderPaths.isAppDataPathComponent(".git") == false)
        #expect(MyCoderPaths.defaultExcludes.contains(".mycoder"))
    }

    @Test func agentResourceDirsUseMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        #expect(MyCoderPaths.skillsDir(homeDirectory: home).path == "/tmp/fake-home/.mycoder/skills")
        #expect(MyCoderPaths.skillDir(id: "demo", homeDirectory: home).path == "/tmp/fake-home/.mycoder/skills/demo")
        #expect(MyCoderPaths.mcpConfigURL(homeDirectory: home).path == "/tmp/fake-home/.mycoder/mcp.json")
        #expect(MyCoderPaths.commandsDir(homeDirectory: home).path == "/tmp/fake-home/.mycoder/commands")
        #expect(MyCoderPaths.pluginsDir(homeDirectory: home).path == "/tmp/fake-home/.mycoder/plugins")
        #expect(MyCoderPaths.logFile(name: "api-server.log", homeDirectory: home).path == "/tmp/fake-home/.mycoder/logs/api-server.log")
        #expect(MyCoderPaths.skillsRegistryRelativePath == ".mycoder/skills/registry.json")
        #expect(MyCoderPaths.mcpRegistryRelativePath == ".mycoder/mcp/registry.json")
    }

    @Test func defaultsKeysUseMycoder() {
        let defaults = TestDefaults("mycoder")
        defer { defaults.removeDomain() }
        #expect(MyCoderDefaults.key("theme") == "com.mycoder.theme")
        MyCoderDefaults.set("dark", "theme", in: defaults)
        #expect(MyCoderDefaults.string("theme", in: defaults) == "dark")
    }

    @Test func globalDatabaseLivesUnderMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        #expect(MyCoderPaths.globalDatabaseURL(homeDirectory: home).path
            == "/tmp/fake-home/.mycoder/mycoder.db")
    }

    @Test func storageResetPlanUsesMycoder() {
        let home = URL(fileURLWithPath: "/tmp/fake-home")
        let plan = StorageResetLogic.plan(for: .fullDatabase, homeDirectory: home)
        #expect(plan.deletesPaths == [
            "/tmp/fake-home/.mycoder/mycoder.db",
            "/tmp/fake-home/.mycoder/projects.json",
            "/tmp/fake-home/.mycoder/projects",
        ])
    }
}
