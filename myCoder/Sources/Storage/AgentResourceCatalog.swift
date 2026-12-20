import Foundation
import MyCoderCore

package struct CatalogMCPTokenSpec: Codable, Equatable {
    package let url: String
    package let method: String
    package let body: String
    package let tokenKeys: [String]

    package init(url: String, method: String, body: String, tokenKeys: [String]) {
        self.url = url
        self.method = method
        self.body = body
        self.tokenKeys = tokenKeys
    }
}

package struct CatalogSkillItem: Codable, Identifiable, Equatable {
    package let id: String
    package let name: String
    package let description: String
    package let category: String
    package let bundlePath: String?
    package let embeddedMarkdown: String?
    package let relatedMCPIds: [String]?
    /// Catalog version of this skill entry (semver-ish, e.g. "1.0.0").
    package let version: String?
    /// Runtime/system dependency ids this skill needs (MCP ids and/or
    /// well-known requirement ids like "node>=18", "python3", "docker").
    package let dependencies: [String]?
    /// Upstream source repository, e.g. "anthropics/skills".
    package let sourceRepo: String?

    package var relatedMCPIDs: [String] { relatedMCPIds ?? [] }
    package var dependencyIDs: [String] { dependencies ?? [] }
package init(id: String, name: String, description: String, category: String, bundlePath: String? = nil, embeddedMarkdown: String? = nil, relatedMCPIds: [String]? = nil, version: String? = nil, dependencies: [String]? = nil, sourceRepo: String? = nil) {
    self.id = id
    self.name = name
    self.description = description
    self.category = category
    self.bundlePath = bundlePath
    self.embeddedMarkdown = embeddedMarkdown
    self.relatedMCPIds = relatedMCPIds
    self.version = version
    self.dependencies = dependencies
    self.sourceRepo = sourceRepo
}
}

package struct CatalogMCPServerItem: Codable, Identifiable, Equatable {
    package let id: String
    package let name: String
    package let description: String
    package let category: String
    package let url: String?
    package let command: String?
    package let args: [String]?
    package let env: [String: String]?
    package let headers: [String: String]?
    /// Transport hint: "stdio" (default when command present) or "http".
    package let transport: String?
    package let fetchInstallToken: CatalogMCPTokenSpec?
    /// Catalog version of this MCP entry (semver-ish).
    package let version: String?
    /// Runtime/system requirements, e.g. ["node>=18", "python3", "docker"].
    package let requires: [String]?
    /// Upstream source repository, e.g. "modelcontextprotocol/servers".
    package let sourceRepo: String?

    package var transportKind: String { transport ?? (command == nil ? "http" : "stdio") }
    package var requirementIDs: [String] { requires ?? [] }
package init(id: String, name: String, description: String, category: String, url: String? = nil, command: String? = nil, args: [String]? = nil, env: [String: String]? = nil, headers: [String: String]? = nil, transport: String? = nil, fetchInstallToken: CatalogMCPTokenSpec? = nil, version: String? = nil, requires: [String]? = nil, sourceRepo: String? = nil) {
    self.id = id
    self.name = name
    self.description = description
    self.category = category
    self.url = url
    self.command = command
    self.args = args
    self.env = env
    self.headers = headers
    self.transport = transport
    self.fetchInstallToken = fetchInstallToken
    self.version = version
    self.requires = requires
    self.sourceRepo = sourceRepo
}
}

package struct AgentResourceCatalogDocument: Codable, Equatable {
    package let version: Int
    package let updatedAt: String
    package let skills: [CatalogSkillItem]
    package let mcpServers: [CatalogMCPServerItem]

    package init(version: Int, updatedAt: String, skills: [CatalogSkillItem], mcpServers: [CatalogMCPServerItem]) {
        self.version = version
        self.updatedAt = updatedAt
        self.skills = skills
        self.mcpServers = mcpServers
    }
}

package enum AgentResourceCatalog {
    /// The bundle used to locate resource files.
    ///
    /// `Bundle.module` crashes on executable targets.  Defaults to
    /// `Bundle.main` (correct for the production .app).  Test suites
    /// inject `Bundle.module` before exercising catalog loading.
    ///
    /// `storedCatalogBundle` is `nonisolated(unsafe)` только потому, что ВСЁ
    /// обращение к нему идёт через `catalogBundle` под замком: тесты
    /// подменяют bundle параллельно с чтением, без замка была гонка.
    private static let catalogBundleLock = NSLock()
    nonisolated(unsafe) private static var storedCatalogBundle: Bundle = .module

    package static var catalogBundle: Bundle {
        get {
            catalogBundleLock.lock()
            defer { catalogBundleLock.unlock() }
            return storedCatalogBundle
        }
        set {
            catalogBundleLock.lock()
            storedCatalogBundle = newValue
            catalogBundleLock.unlock()
        }
    }

    /// - Input: `bundle`.
    /// - Output: документ каталога.
    /// - What: находит JSON-ресурс, читает и декодирует; бросает catalogMissing.
    /// - Dependencies: `locateResource`, `load(from:)`, `AgentResourceInstallError`.
    package static func loadBundled(bundle: Bundle = catalogBundle) throws -> AgentResourceCatalogDocument {
        guard let url = locateResource(named: "agent_resource_catalog", ext: "json", preferred: bundle) else {
            throw AgentResourceInstallError.catalogMissing
        }
        let data = try Data(contentsOf: url)
        return try load(from: data)
    }

    /// Robustly locate a bundled resource. The SPM executable target ships
    /// resources in a nested `MyCoder_MyCoder.bundle` (or an injected test
    /// module bundle), NOT directly in `Bundle.main` — so searching only
    /// `.main` yielded "catalog missing" in the packaged .app (plan Раздел 13 п.9).
    /// We probe the preferred bundle, all loaded bundles, and any nested
    /// `.bundle` under their resource dirs, including a resource subdirectory
    /// (`Catalog/` for the catalogs, `PromptArchive/` for the prompt archive).
    /// - Input: `name` — String, `ext` — String, `preferred` — Bundle, `subdirectory` — String
    /// - Output: URL?
    /// - What: Robustly locate a bundled resource. The SPM executable target ships resources in a nested `MyCoder_MyCoder.bundle` (or an injected test module bundle), NOT directly in `Bundle.main` — so searching only `.main` yielded "catalog missing" in the packaged .app (plan Раздел 13 п.9). We probe the preferred bundle, all loaded bundles, and any nested `.bundle` under their resource dirs, including a resource subdirectory (`Catalog/` for the catalogs, `PromptArchive/` for the prompt archive).
    /// - Dependencies: `Bundle`, `Catalog`, `Bundle.allBundles`, `Bundle.allFrameworks`, `FileManager.default`
    package static func locateResource(named name: String, ext: String, preferred: Bundle,
                               subdirectory: String = "Catalog") -> URL? {
        var candidates: [Bundle] = [preferred, .main]
        candidates.append(contentsOf: Bundle.allBundles)
        candidates.append(contentsOf: Bundle.allFrameworks)

        // Also consider nested resource bundles inside each candidate's
        // Contents/Resources (SPM packages resources into <Target>_<Product>.bundle).
        for base in candidates {
            var isDirectory: ObjCBool = false
            // Most loaded bundles have no resources folder: that is not an error.
            if let resURL = base.resourceURL,
               FileManager.default.fileExists(atPath: resURL.path, isDirectory: &isDirectory),
               isDirectory.boolValue,
               let entries = AppLog.attempt("List resources of \(base.bundleURL.lastPathComponent)", {
                   try FileManager.default.contentsOfDirectory(at: resURL, includingPropertiesForKeys: nil)
               }) {
                for entry in entries where entry.pathExtension == "bundle" {
                    if let nested = Bundle(url: entry) { candidates.append(nested) }
                }
            }
        }

        var seen = Set<String>()
        for b in candidates {
            let key = b.bundleURL.path
            if seen.contains(key) { continue }
            seen.insert(key)
            if let url = b.url(forResource: name, withExtension: ext)
                ?? b.url(forResource: name, withExtension: ext, subdirectory: subdirectory) {
                return url
            }
        }
        return nil
    }

    /// - Input: данные.
    /// - Output: документ каталога.
    /// - What: JSONDecoder с дефолтными ключами.
    /// - Dependencies: `AgentResourceCatalogDocument`.
    package static func load(from data: Data) throws -> AgentResourceCatalogDocument {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys
        return try decoder.decode(AgentResourceCatalogDocument.self, from: data)
    }
}

package enum AgentResourceLibraryLogic {
    /// - Input: навыки и запрос.
    /// - Output: отфильтрованные навыки.
    /// - What: ищет по name/description/category/id.
    /// - Dependencies: `filterCatalogItems`.
    package static func filterSkills(_ skills: [CatalogSkillItem], query: String) -> [CatalogSkillItem] {
        filterCatalogItems(skills, query: query) { item in
            [item.name, item.description, item.category, item.id]
        }
    }

    /// - Input: серверы и запрос.
    /// - Output: отфильтрованные серверы.
    /// - What: ищет по name/description/category/id.
    /// - Dependencies: `filterCatalogItems`.
    package static func filterMCPServers(_ servers: [CatalogMCPServerItem], query: String) -> [CatalogMCPServerItem] {
        filterCatalogItems(servers, query: query) { item in
            [item.name, item.description, item.category, item.id]
        }
    }

    /// - Input: id навыка и home.
    /// - Output: true, если файл навыка существует.
    /// - What: проверяет путь skillFile.
    /// - Dependencies: `MyCoderPaths.skillFile`, `FileManager`.
    package static func isSkillInstalled(id: String, homeDirectory: URL) -> Bool {
        let paths = [
            MyCoderPaths.skillFile(id: id, homeDirectory: homeDirectory)
        ]
        return paths.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// - Input: id MCP и home.
    /// - Output: true, если сервер прописан в mcp.json.
    /// - What: читает конфиг и ищет id среди серверов.
    /// - Dependencies: `MyCoderPaths.mcpConfigURL`, `JSONSerialization`.
    package static func isMCPInstalled(id: String, homeDirectory: URL) -> Bool {
        let candidates = [
            MyCoderPaths.mcpConfigURL(homeDirectory: homeDirectory)
        ]
        for url in candidates {
            // Нет файла конфигурации — обычное дело; ошибка чтения или разбора существующего видна в логе.
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = AppLog.attempt("Read MCP config \(url.path)", { try Data(contentsOf: url) }),
                  let json = AppLog.attempt("Parse MCP config \(url.path)", {
                      try JSONSerialization.jsonObject(with: data)
                  }) as? [String: Any] else {
                continue
            }
            let servers = (json["mcpServers"] as? [String: Any]) ?? json
            if servers[id] != nil {
                return true
            }
        }
        return false
    }

    /// - Input: элементы, запрос, извлекатель текстовых полей.
    /// - Output: элементы, содержащие запрос в одном из полей.
    /// - What: общий фильтр поиска каталога без учёта регистра.
    /// - Dependencies: нет.
    private static func filterCatalogItems<T>(
        _ items: [T],
        query: String,
        fields: (T) -> [String]
    ) -> [T] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter { item in
            fields(item).contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }
    }
}

package enum AgentResourceInstallError: LocalizedError {
    case catalogMissing
    case skillSourceMissing(String)
    case tokenFetchFailed(String)
    case writeFailed(String)

    package var errorDescription: String? {
        switch self {
        case .catalogMissing:
            return "Resource catalog is missing from the app bundle."
        case .skillSourceMissing(let id):
            return "Skill source is missing for \(id)."
        case .tokenFetchFailed(let message):
            return "Failed to fetch MCP install token: \(message)"
        case .writeFailed(let message):
            return "Failed to write resource files: \(message)"
        }
    }
}
