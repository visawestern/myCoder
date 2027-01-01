import Foundation

import MyCoderCore
import MyCoderStorage
package struct MCPServerEntry: Identifiable, Equatable, Sendable {
    package let id: String
    package let name: String
    package let command: String?
    package let isEnabled: Bool
    /// URL of an HTTP-transport MCP server (nil for stdio servers).
    package let url: String?
    /// Launch arguments for a stdio-transport MCP server.
    package let args: [String]
    /// Extra environment for the server process (`env` in mcp.json).
    package let env: [String: String]
    /// Working directory for the server process (`cwd` in mcp.json).
    package let cwd: String?

    package init(id: String, name: String, command: String?, isEnabled: Bool,
         url: String? = nil, args: [String] = [],
         env: [String: String] = [:], cwd: String? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.isEnabled = isEnabled
        self.url = url
        self.args = args
        self.env = env
        self.cwd = cwd
    }
}

package struct SkillEntry: Identifiable, Equatable {
    package let id: String
    package let name: String
    package let path: String
    package let source: String

    package init(id: String, name: String, path: String, source: String) {
        self.id = id
        self.name = name
        self.path = path
        self.source = source
    }

}

package struct PluginEntry: Identifiable, Equatable {
    package let id: String
    package let name: String
    package var isEnabled: Bool
    package let path: String

    package init(id: String, name: String, isEnabled: Bool, path: String) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.path = path
    }

    private static let disabledKey = "disabledPlugins"

    /// - Input: id плагина и домен настроек.
    /// - Output: нет.
    /// - What: переключает id в списке отключённых и сохраняет на MainActor,
    ///   чтобы параллельные переключения не теряли изменения друг друга.
    /// - Dependencies: `PluginToggleLogic.toggledDisabledIDs`, `defaults`.
    @MainActor
    package static func togglePlugin(id: String, defaults: UserDefaults = .standard) {
        let disabled = defaults.stringArray(forKey: disabledKey) ?? []
        defaults.set(PluginToggleLogic.toggledDisabledIDs(disabled, pluginID: id), forKey: disabledKey)
    }

    /// - Input: id плагина и домен настроек.
    /// - Output: true, если плагин отключён.
    /// - What: читает список disabled и инвертирует isEnabled.
    /// - Dependencies: `PluginToggleLogic`, `defaults`.
    package static func isPluginDisabled(id: String, defaults: UserDefaults = .standard) -> Bool {
        let disabled = defaults.stringArray(forKey: disabledKey) ?? []
        return !PluginToggleLogic.isEnabled(pluginID: id, disabledIDs: disabled)
    }
}

package enum AgentResourcesLoader {
    /// - Input: home.
    /// - Output: конфигурации MCP-серверов.
    /// - What: читает mcp.json и парсит серверы.
    /// - Dependencies: `MyCoderPaths.mcpConfigURL`, `parseMCPConfig`.
    package static func loadMCPServers(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [MCPServerEntry] {
        let candidates = [
            MyCoderPaths.mcpConfigURL(homeDirectory: homeDirectory)
        ]
        for url in candidates {
            if let servers = parseMCPConfig(at: url) {
                return servers
            }
        }
        return []
    }

    /// - Input: home.
    /// - Output: найденные навыки.
    /// - What: обходит каталоги навыков и читает SKILL.md.
    /// - Dependencies: `MyCoderPaths.skillsDir`, `SkillEntry`, `FileManager`.
    package static func loadSkills(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [SkillEntry] {
        let roots = [
            (MyCoderPaths.skillsDir(homeDirectory: homeDirectory), "myCoder")
        ]
        var results: [SkillEntry] = []
        for (root, source) in roots {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for folder in contents where folder.hasDirectoryPath {
                let skillFile = folder.appendingPathComponent("SKILL.md")
                guard FileManager.default.fileExists(atPath: skillFile.path) else { continue }
                results.append(SkillEntry(
                    id: folder.lastPathComponent,
                    name: folder.lastPathComponent,
                    path: skillFile.path,
                    source: source
                ))
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// - Input: home и домен настроек.
    /// - Output: установленные плагины.
    /// - What: читает каталог плагинов и собирает записи.
    /// - Dependencies: `MyCoderPaths.pluginsDir`, `PluginEntry`.
    package static func loadPlugins(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        defaults: UserDefaults = .standard
    ) -> [PluginEntry] {
        let root = MyCoderPaths.pluginsDir(homeDirectory: homeDirectory)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return contents.compactMap { folder -> PluginEntry? in
            guard folder.hasDirectoryPath else { return nil }
            let manifest = folder.appendingPathComponent("plugin.json")
            let name: String
            if let data = try? Data(contentsOf: manifest),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let manifestName = json["name"] as? String {
                name = manifestName
            } else {
                name = folder.lastPathComponent
            }
            let manifestExists = (try? manifest.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            let id = folder.lastPathComponent
            let disabledByUser = PluginEntry.isPluginDisabled(id: id, defaults: defaults)
            let enabled = manifestExists && !disabledByUser
            return PluginEntry(
                id: id,
                name: name,
                isEnabled: enabled,
                path: folder.path
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// - Input: home.
    /// - Output: пользовательские команды.
    /// - What: делегирует `CommandFileManager.load`.
    /// - Dependencies: `CommandFileManager`.
    package static func loadCommands(homeDirectory: URL, state: any CommandDisabledStateStore) throws -> [CommandEntry] {
        try CommandFileManager.load(homeDirectory: homeDirectory, state: state)
    }

    /// - Input: навыки и запрос.
    /// - Output: отфильтрованные по имени/описанию.
    /// - What: пустой запрос возвращает всё, иначе case-insensitive поиск.
    /// - Dependencies: `SkillEntry`.
    package static func filterSkills(_ skills: [SkillEntry], query: String) -> [SkillEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return skills }
        return skills.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.source.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// - Input: элементы, запрос, извлекатель имени.
    /// - Output: отфильтрованные элементы.
    /// - What: пустой запрос возвращает всё, иначе case-insensitive поиск по имени.
    /// - Dependencies: нет.
    package static func filterEntries<T>(_ entries: [T], query: String, name: (T) -> String) -> [T] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter { name($0).localizedCaseInsensitiveContains(trimmed) }
    }

    /// - Input: URL конфига.
    /// - Output: серверы или nil при ошибке.
    /// - What: читает JSON и разбирает mcpServers.
    /// - Dependencies: `JSONSerialization`, `MCPServerEntry`.
    private static func parseMCPConfig(at url: URL) -> [MCPServerEntry]? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let serversObject = (json["mcpServers"] as? [String: Any]) ?? json
        guard !serversObject.isEmpty else { return [] }

        return serversObject.compactMap { key, value -> MCPServerEntry? in
            guard let config = value as? [String: Any] else { return nil }
            let url = config["url"] as? String
            let command = (config["command"] as? String) ?? url
            let args = config["args"] as? [String] ?? []
            let disabled = config["disabled"] as? Bool ?? false
            let env = (config["env"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            return MCPServerEntry(
                id: key,
                name: key,
                command: command,
                isEnabled: !disabled,
                url: url,
                args: args,
                env: env,
                cwd: config["cwd"] as? String
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

package enum PlusMenuCapabilityLogic {
    /// - Input: все пункты и доступность инструментов.
    /// - Output: видимые пункты.
    /// - What: без инструментов оставляет только вложения и фото.
    /// - Dependencies: `PlusMenuItem`.
    package static func visibleItems(_ all: [PlusMenuItem], canUseTools: Bool) -> [PlusMenuItem] {
        guard canUseTools else {
            return all.filter { $0 == .addAttachment || $0 == .addPhoto }
        }
        return all
    }
}
