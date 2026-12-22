import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Покрытие AgentResourcesLoader с реальной временной файловой системой:
/// парсинг mcp.json, загрузка скиллов/плагинов, фильтрация.
@MainActor
@Suite("AgentResourcesLoader — файловая система")
struct AgentResourcesLoaderFSTests {

    private func makeTempHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-resources-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - loadMCPServers / parseMCPConfig

    @Test("loadMCPServers: читает mcp.json с полным набором полей")
    func mcpConfigParses() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let config = MyCoderPaths.mcpConfigURL(homeDirectory: home)
        try write("""
        {
          "mcpServers": {
            "filesystem": {
              "command": "npx",
              "args": ["-y", "@modelcontextprotocol/server-filesystem"],
              "disabled": true
            },
            "http-server": {
              "url": "https://example.com/mcp"
            },
            "broken": {
              "args": []
            }
          }
        }
        """, to: config)
        let servers = AgentResourcesLoader.loadMCPServers(homeDirectory: home)
        #expect(servers.count == 3)
        let fs = try #require(servers.first { $0.id == "filesystem" })
        #expect(fs.command == "npx")
        #expect(fs.args == ["-y", "@modelcontextprotocol/server-filesystem"])
        #expect(!fs.isEnabled, "disabled: true → выключен")
        let http = try #require(servers.first { $0.id == "http-server" })
        #expect(http.url == "https://example.com/mcp")
        #expect(http.command == "https://example.com/mcp", "command fallback на url")
        #expect(http.isEnabled)
        let broken = try #require(servers.first { $0.id == "broken" })
        #expect(broken.command == nil)
        #expect(broken.isEnabled)
    }

    @Test("loadMCPServers: манифест без обёртки mcpServers")
    func mcpConfigTopLevelServers() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(#"{"server-a": {"command": "x"}}"#, to: MyCoderPaths.mcpConfigURL(homeDirectory: home))
        let servers = AgentResourcesLoader.loadMCPServers(homeDirectory: home)
        #expect(servers.count == 1)
        #expect(servers.first?.id == "server-a")
    }

    @Test("loadMCPServers: нет файла/невалидный JSON → пусто")
    func mcpConfigMissingOrBad() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(AgentResourcesLoader.loadMCPServers(homeDirectory: home).isEmpty)
        try write("not json", to: MyCoderPaths.mcpConfigURL(homeDirectory: home))
        #expect(AgentResourcesLoader.loadMCPServers(homeDirectory: home).isEmpty)
        try write(#"{"mcpServers": {}}"#, to: MyCoderPaths.mcpConfigURL(homeDirectory: home))
        #expect(AgentResourcesLoader.loadMCPServers(homeDirectory: home).isEmpty)
    }

    // MARK: - loadSkills

    @Test("loadSkills: читает папки с SKILL.md, сортирует")
    func skillsLoadSorted() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let skills = MyCoderPaths.skillsDir(homeDirectory: home)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try write("# Skill B", to: skills.appendingPathComponent("beta/SKILL.md"))
        try write("# Skill A", to: skills.appendingPathComponent("alpha/SKILL.md"))
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("no-skill"), withIntermediateDirectories: true)
        let loaded = AgentResourcesLoader.loadSkills(homeDirectory: home)
        #expect(loaded.map(\.name) == ["alpha", "beta"])
        #expect(loaded.allSatisfy { $0.source == "myCoder" })
        #expect(loaded.first?.path.hasSuffix("alpha/SKILL.md") == true)
    }

    // MARK: - loadPlugins

    @Test("loadPlugins: манифест, без манифеста, disabled")
    func pluginsLoadVariants() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let plugins = MyCoderPaths.pluginsDir(homeDirectory: home)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        try write(#"{"name": "My Plugin"}"#, to: plugins.appendingPathComponent("my-plugin/plugin.json"))
        try FileManager.default.createDirectory(at: plugins.appendingPathComponent("plain"), withIntermediateDirectories: true)
        try write("file", to: plugins.appendingPathComponent("not-a-plugin.txt"))
        let defaults = TestDefaults(#function)
        let loaded = AgentResourcesLoader.loadPlugins(homeDirectory: home, defaults: defaults)
        let byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        #expect(byID["my-plugin"]?.name == "My Plugin")
        #expect(byID["my-plugin"]?.isEnabled == true)
        #expect(byID["plain"]?.name == "plain", "нет манифеста → имя папки")
        #expect(byID["plain"]?.isEnabled == false, "нет манифеста → отключён")
        #expect(!byID.keys.contains("not-a-plugin.txt"), "файлы не плагины")
    }

    @Test("loadPlugins: disabled-плагин выключен (UserDefaults)")
    func pluginsDisabledState() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let id = "plugin-disabled-\(UUID().uuidString)"
        let plugins = MyCoderPaths.pluginsDir(homeDirectory: home)
        let dir = plugins.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try write("{}", to: dir.appendingPathComponent("plugin.json"))
        let defaults = TestDefaults(#function)
        let otherDefaults = TestDefaults("other-plugin-profile")
        defaults.set(["already-disabled"], forKey: "disabledPlugins")
        otherDefaults.set(["other-profile-disabled"], forKey: "disabledPlugins")

        PluginEntry.togglePlugin(id: id, defaults: defaults)
        let disabled = AgentResourcesLoader.loadPlugins(homeDirectory: home, defaults: defaults)
        let unrelated = AgentResourcesLoader.loadPlugins(homeDirectory: home, defaults: otherDefaults)
        #expect(disabled.first?.id == id)
        #expect(disabled.first?.isEnabled == false)
        #expect(unrelated.first?.isEnabled == true)
        #expect(PluginEntry.isPluginDisabled(id: id, defaults: defaults))

        PluginEntry.togglePlugin(id: id, defaults: defaults)
        let restored = AgentResourcesLoader.loadPlugins(homeDirectory: home, defaults: defaults)
        #expect(restored.first?.isEnabled == true)
        #expect(defaults.stringArray(forKey: "disabledPlugins") == ["already-disabled"])
        #expect(otherDefaults.stringArray(forKey: "disabledPlugins") == ["other-profile-disabled"])
    }

    // MARK: - filterEntries

    @Test("filterEntries: фильтр по имени, пустой query → все")
    func filterEntriesCases() {
        let entries = [MCPServerEntry(id: "a", name: "Alpha", command: nil, isEnabled: true),
                       MCPServerEntry(id: "b", name: "Beta", command: nil, isEnabled: true)]
        #expect(AgentResourcesLoader.filterEntries(entries, query: "") { $0.name }.count == 2)
        #expect(AgentResourcesLoader.filterEntries(entries, query: "   ") { $0.name }.count == 2)
        #expect(AgentResourcesLoader.filterEntries(entries, query: "alpha") { $0.name }.map(\.id) == ["a"])
        #expect(AgentResourcesLoader.filterEntries(entries, query: "BETA") { $0.name }.map(\.id) == ["b"])
        #expect(AgentResourcesLoader.filterEntries(entries, query: "zzz") { $0.name }.isEmpty)
    }
}
