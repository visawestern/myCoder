import Foundation

import MyCoderCore
import MyCoderStorage
/// Persistent registry of installed language server (LSP) metadata.
/// Stored at `~/.mycoder/lsp/registry.json`, mirroring the MCP registry
/// (`~/.mycoder/mcp/registry.json`). Records version/source/enabled state so
/// the filesystem/discovery scan alone does not have to recover them.
package struct InstalledLSPRecord: Codable, Identifiable, Equatable {
    package enum Source: String, Codable { case mimo, cursor }

    package let id: String
    package var version: String
    package var installedAt: Date
    package var source: Source
    package var isEnabled: Bool
    package var command: String
    package var args: [String]
    package var languages: [String]

    package init(id: String, version: String, installedAt: Date, source: Source, isEnabled: Bool, command: String, args: [String], languages: [String]) {
        self.id = id
        self.version = version
        self.installedAt = installedAt
        self.source = source
        self.isEnabled = isEnabled
        self.command = command
        self.args = args
        self.languages = languages
    }

}

package struct LSPRegistryDocument: Codable, Equatable {
    package var servers: [InstalledLSPRecord]

    package init(servers: [InstalledLSPRecord]) {
        self.servers = servers
    }

}

package enum LSPRegistryManager {
    package static let registryRelativePath = MyCoderPaths.lspRegistryRelativePath

    /// - Input: `homeDirectory`.
    /// - Output: URL файла реестра.
    /// - What: добавляет относительный путь реестра.
    /// - Dependencies: `registryRelativePath`.
    package static func registryURL(homeDirectory: URL) -> URL {
        homeDirectory.appendingPathComponent(registryRelativePath)
    }

    /// - Input: каталог и fileManager.
    /// - Output: установленные записи LSP или [].
    /// - What: читает JSON с ISO8601-датами.
    /// - Dependencies: `registryURL`, `JSONDecoder`, `InstalledLSPRecord`.
    package static func load(homeDirectory: URL, fileManager: FileManager = .default) -> [InstalledLSPRecord] {
        let url = registryURL(homeDirectory: homeDirectory)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let doc = try? decoder.decode(LSPRegistryDocument.self, from: data) else {
            // Keep the unreadable file: the next save would overwrite it (F29).
            UnreadableFileQuarantine.preserve(url, fileManager: fileManager)
            return []
        }
        var unique: [String: InstalledLSPRecord] = [:]
        for record in doc.servers {
            unique[record.id] = record
        }
        return unique.values.sorted { $0.id < $1.id }
    }

    /// - Input: записи, каталог, fileManager.
    /// - Output: нет; бросает при ошибке записи.
    /// - What: создаёт каталог и пишет JSON с ISO8601-датами.
    /// - Dependencies: `registryURL`, `JSONEncoder`.
    package static func save(_ records: [InstalledLSPRecord], homeDirectory: URL, fileManager: FileManager = .default) throws {
        let url = registryURL(homeDirectory: homeDirectory)
        let dir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(LSPRegistryDocument(servers: records))
        try data.write(to: url, options: .atomic)
    }

    /// Register a newly discovered/added server. Keeps prior enabled state.
    @discardableResult
    /// - Input: `record` — InstalledLSPRecord, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Register a newly discovered/added server. Keeps prior enabled state.
    /// - Dependencies: `InstalledLSPRecord`, `FileManager`
    package static func upsert(_ record: InstalledLSPRecord, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            let previousEnabled = records[idx].isEnabled
            var updated = record
            updated.isEnabled = previousEnabled
            records[idx] = updated
        } else {
            records.append(record)
        }
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    @discardableResult
    /// - Input: id, флаг, каталог, fileManager.
    /// - Output: true, если запись найдена и сохранена.
    /// - What: меняет isEnabled у записи и сохраняет.
    /// - Dependencies: `load`, `save`.
    package static func setEnabled(id: String, enabled: Bool, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records[idx].isEnabled = enabled
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }

    @discardableResult
    /// - Input: id, домашний каталог, fileManager.
    /// - Output: true, если запись была удалена.
    /// - What: загружает записи, удаляет по id и сохраняет.
    /// - Dependencies: `load`, `save`.
    package static func remove(id: String, homeDirectory: URL, fileManager: FileManager = .default) throws -> Bool {
        var records = load(homeDirectory: homeDirectory, fileManager: fileManager)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return false }
        records.remove(at: idx)
        try save(records, homeDirectory: homeDirectory, fileManager: fileManager)
        return true
    }
}
