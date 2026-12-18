import Foundation

import MyCoderCore
import MyCoderStorage
/// Persistent registry of installed skills' metadata (plan Раздел 3 Блок 1 п.10).
/// Stored at `~/.mycoder/skills/registry.json` because the filesystem scan
/// (AgentResourcesLoader.loadSkills) can't recover version/enabled/source.
package struct InstalledSkillRecord: Codable, Identifiable, Equatable {
    package let id: String
    package var version: String
    package var installedAt: Date
    package var source: String          // "mimo" | "cursor"
    package var isEnabled: Bool
    package var path: String
}

package struct SkillsRegistryDocument: Codable, Equatable {
    package var skills: [InstalledSkillRecord]
}

package enum SkillRegistryManager {
    package static let registryRelativePath = MyCoderPaths.skillsRegistryRelativePath

    /// - Input: home.
    /// - Output: URL файла реестра.
    /// - What: добавляет относительный путь реестра.
    /// - Dependencies: `registryRelativePath`.
    package static func registryURL(homeDirectory: URL) -> URL {
        homeDirectory.appendingPathComponent(registryRelativePath)
    }

    // MARK: - Read

    /// - Input: home и fileManager.
    /// - Output: установленные навыки или [].
    /// - What: читает JSON реестра с ISO8601-датами.
    /// - Dependencies: `registryURL`, `JSONDecoder`, `InstalledSkillRecord`.
    package static func load(homeDirectory: URL, fileManager: FileManager = .default) -> [InstalledSkillRecord] {
        let url = registryURL(homeDirectory: homeDirectory)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let doc = try? decoder.decode(SkillsRegistryDocument.self, from: data) else { return [] }
        var unique: [String: InstalledSkillRecord] = [:]
        for record in doc.skills {
            unique[record.id] = record
        }
        return unique.values.sorted { $0.id < $1.id }
    }

    // MARK: - Write

    /// - Input: записи навыков, home, fileManager.
    /// - Output: нет; бросает при ошибке записи.
    /// - What: создаёт каталог и пишет JSON с ISO8601-датами.
    /// - Dependencies: `registryURL`, `JSONEncoder`.
    package static func save(_ records: [InstalledSkillRecord], homeDirectory: URL, fileManager: FileManager = .default) throws {
        let url = registryURL(homeDirectory: homeDirectory)
        let dir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(SkillsRegistryDocument(skills: records))
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Mutations

    /// Upsert a record (create or update by id).
    /// - Input: `record` — InstalledSkillRecord, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: нет
    /// - What: Upsert a record (create or update by id).
    /// - Dependencies: `InstalledSkillRecord`, `FileManager`
    package static func upsert(_ record: InstalledSkillRecord, homeDirectory: URL, fileManager: FileManager = .default) throws {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            records[idx] = record
        } else {
            records.append(record)
        }
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
    }

    /// Toggle enabled state for a skill (plan Блок 1 п.4).
    @discardableResult
    /// - Input: `id` — String, `enabled` — Bool, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Toggle enabled state for a skill (plan Блок 1 п.4).
    /// - Dependencies: `FileManager`
    package static func setEnabled(id: String, enabled: Bool, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records[idx].isEnabled = enabled
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    /// Remove a record (plan Блок 1 п.6).
    @discardableResult
    /// - Input: `id` — String, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Remove a record (plan Блок 1 п.6).
    /// - Dependencies: `FileManager`
    package static func remove(id: String, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records.remove(at: idx)
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    /// Check if an update is available by comparing installed version vs catalog (plan Блок 1 п.7).
    /// - Input: `id` — String, `catalogVersion` — String, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Check if an update is available by comparing installed version vs catalog (plan Блок 1 п.7).
    /// - Dependencies: `FileManager`
    package static func updateAvailable(for id: String, catalogVersion: String, homeDirectory: URL, fileManager: FileManager = .default) -> Bool {
        let records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let record = records.first(where: { $0.id == id }) else { return false }
        return record.version != catalogVersion && !catalogVersion.isEmpty
    }
}

/// Persistent registry of installed MCP servers' metadata (plan Раздел 4 Блок 1 п.9).
/// Stored at `~/.mycoder/mcp/registry.json`.
package struct InstalledMCPRecord: Codable, Identifiable, Equatable {
    package enum Source: String, Codable { case mimo, cursor }
    package enum Transport: String, Codable { case stdio, http }

    package let id: String
    package var version: String
    package var installedAt: Date
    package var source: Source
    package var isEnabled: Bool
    package var transport: Transport
    package var lastHealthCheck: Date?
    package var lastHealthStatus: Bool?
}

package struct MCPRegistryDocument: Codable, Equatable {
    package var servers: [InstalledMCPRecord]
}

package enum MCPRegistryManager {
    package static let registryRelativePath = MyCoderPaths.mcpRegistryRelativePath

    /// - Input: home.
    /// - Output: URL файла реестра.
    /// - What: добавляет относительный путь реестра.
    /// - Dependencies: `registryRelativePath`.
    package static func registryURL(homeDirectory: URL) -> URL {
        homeDirectory.appendingPathComponent(registryRelativePath)
    }

    /// - Input: home и fileManager.
    /// - Output: установленные MCP-серверы или [].
    /// - What: читает JSON реестра с ISO8601-датами.
    /// - Dependencies: `registryURL`, `JSONDecoder`, `InstalledMCPRecord`.
    package static func load(homeDirectory: URL, fileManager: FileManager = .default) -> [InstalledMCPRecord] {
        let url = registryURL(homeDirectory: homeDirectory)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let doc = try? decoder.decode(MCPRegistryDocument.self, from: data) else { return [] }
        var unique: [String: InstalledMCPRecord] = [:]
        for record in doc.servers {
            unique[record.id] = record
        }
        return unique.values.sorted { $0.id < $1.id }
    }

    /// - Input: записи, home, fileManager.
    /// - Output: нет; бросает при ошибке записи.
    /// - What: создаёт каталог и пишет JSON с ISO8601-датами.
    /// - Dependencies: `registryURL`, `JSONEncoder`.
    package static func save(_ records: [InstalledMCPRecord], homeDirectory: URL, fileManager: FileManager = .default) throws {
        let url = registryURL(homeDirectory: homeDirectory)
        let dir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(MCPRegistryDocument(servers: records))
        try data.write(to: url, options: .atomic)
    }

    @discardableResult
    /// - Input: запись, home, fileManager.
    /// - Output: true, если сохранено.
    /// - What: заменяет по id или добавляет и сохраняет.
    /// - Dependencies: `load`, `save`.
    package static func upsert(_ record: InstalledMCPRecord, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            records[idx] = record
        } else {
            records.append(record)
        }
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    @discardableResult
    /// - Input: id, флаг, home, fileManager.
    /// - Output: true, если запись найдена и сохранена.
    /// - What: меняет isEnabled и сохраняет.
    /// - Dependencies: `load`, `save`.
    package static func setEnabled(id: String, enabled: Bool, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records[idx].isEnabled = enabled
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    @discardableResult
    /// - Input: id, home, fileManager.
    /// - Output: true, если запись удалена.
    /// - What: удаляет по id и сохраняет.
    /// - Dependencies: `load`, `save`.
    package static func remove(id: String, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records.remove(at: idx)
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    @discardableResult
    /// - Input: id, дата, home, fileManager.
    /// - Output: true, если запись найдена и сохранена.
    /// - What: пишет lastHealthCheck и сохраняет.
    /// - Dependencies: `load`, `save`.
    package static func updateHealthCheck(id: String, at date: Date, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records[idx].lastHealthCheck = date
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    /// Persists the liveness result of the most recent real health check
    /// (E11). `status` is the outcome of an actual probe, so the Settings dot
    /// reflects health rather than the enabled preference.
    @discardableResult
    /// - Input: `id` — String, `status` — Bool, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Persists the liveness result of the most recent real health check (E11). `status` is the outcome of an actual probe, so the Settings dot reflects health rather than the enabled preference.
    /// - Dependencies: `FileManager`
    package static func updateHealthStatus(id: String, status: Bool, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records[idx].lastHealthStatus = status
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    /// Whether a catalog version differs from the installed one (plan Раздел 4
    /// Блок 1 п.7) — surfaces the "Update" action in the library UI.
    /// - Input: `id` — String, `catalogVersion` — String, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Whether a catalog version differs from the installed one (plan Раздел 4 Блок 1 п.7) — surfaces the "Update" action in the library UI.
    /// - Dependencies: `FileManager`
    package static func updateAvailable(for id: String, catalogVersion: String, homeDirectory: URL, fileManager: FileManager = .default) -> Bool {
        let records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let record = records.first(where: { $0.id == id }) else { return false }
        return record.version != catalogVersion && !catalogVersion.isEmpty
    }
}
