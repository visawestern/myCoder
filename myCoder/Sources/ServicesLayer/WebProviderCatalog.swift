import Foundation

import MyCoderCore
import MyCoderStorage
// ═══════════════════════════════════════════════════════════════════════════
// Round 9 — Web model discovery from the actual page (TDD implementation).
//
// Discovery uses the vendor-specific selectors from
// `web_providers_catalog.json`, not hardcoded strings. Failure to discover
// is surfaced explicitly instead of silently falling back to vendor
// defaults, so stale hardcoded lists are never presented as live.
// ═══════════════════════════════════════════════════════════════════════════

    /// Catalog JSON structure for one vendor entry.
    private struct WebVendorCatalogEntryDTO: Decodable {
        package let id: String
        package let models: [String]?
        package let chatURL: String?
        package let loginURL: String?
        package let selectors: Selectors
        package struct Selectors: Decodable {
            package let input: String?
            package let sendButton: String?
            package let responseContainer: String?
            package let stopButton: String?
            package let modelDropdown: String?
            package let effortDropdown: String?
            package let modelButton: String?
            package let modelItem: String?
            package let newChatTexts: [String]?
            package let newChatSelector: String?
            package let modeSelect: String?
            package let thinkingSelect: String?
            package let effortItem: String?
            package let modeItem: String?

            package init(input: String? = nil, sendButton: String? = nil, responseContainer: String? = nil, stopButton: String? = nil, modelDropdown: String? = nil, effortDropdown: String? = nil, modelButton: String? = nil, modelItem: String? = nil, newChatTexts: [String]? = nil, newChatSelector: String? = nil, modeSelect: String? = nil, thinkingSelect: String? = nil, effortItem: String? = nil, modeItem: String? = nil) {
                self.input = input
                self.sendButton = sendButton
                self.responseContainer = responseContainer
                self.stopButton = stopButton
                self.modelDropdown = modelDropdown
                self.effortDropdown = effortDropdown
                self.modelButton = modelButton
                self.modelItem = modelItem
                self.newChatTexts = newChatTexts
                self.newChatSelector = newChatSelector
                self.modeSelect = modeSelect
                self.thinkingSelect = thinkingSelect
                self.effortItem = effortItem
                self.modeItem = modeItem
            }
        }
    }

/// Catalog-backed selectors/URLs for each web-chat vendor.
/// Source of truth: `myCoder/Sources/Storage/Resources/Catalog/web_providers_catalog.json`
package struct WebProviderCatalog {
    package struct VendorEntry: Equatable {
        package let id: String
        package let models: [String]
        package let input: String?
        package let sendButton: String?
        package let responseContainer: String?
        package let stopButton: String?
        package let modelDropdown: String
        package let effortDropdown: String?
        package let modelButton: String?
        package let modelItem: String?
        package let newChatTexts: [String]?
        package let newChatSelector: String?
        package let modeSelect: String?
        package let thinkingSelect: String?
        package let effortItem: String?
        package let modeItem: String?

        package init(id: String, models: [String], input: String? = nil, sendButton: String? = nil, responseContainer: String? = nil, stopButton: String? = nil, modelDropdown: String, effortDropdown: String? = nil, modelButton: String? = nil, modelItem: String? = nil, newChatTexts: [String]? = nil, newChatSelector: String? = nil, modeSelect: String? = nil, thinkingSelect: String? = nil, effortItem: String? = nil, modeItem: String? = nil) {
            self.id = id
            self.models = models
            self.input = input
            self.sendButton = sendButton
            self.responseContainer = responseContainer
            self.stopButton = stopButton
            self.modelDropdown = modelDropdown
            self.effortDropdown = effortDropdown
            self.modelButton = modelButton
            self.modelItem = modelItem
            self.newChatTexts = newChatTexts
            self.newChatSelector = newChatSelector
            self.modeSelect = modeSelect
            self.thinkingSelect = thinkingSelect
            self.effortItem = effortItem
            self.modeItem = modeItem
        }

    }

    private struct RootDTO: Decodable { let vendors: [WebVendorCatalogEntryDTO] }

    private let entries: [String: VendorEntry]

    private init(entries: [String: VendorEntry], loginURLs: [String: String] = [:]) {
        self.entries = entries
        self.loginURLs = loginURLs
    }

    /// Decodes the catalog, building both the selector map and login URLs.
    /// - Input: `data` — Data
    /// - Output: WebProviderCatalog
    /// - What: Decodes the catalog, building both the selector map and login URLs.
    /// - Dependencies: `WebProviderCatalog`, `JSONDecoder`, `RootDTO.self`, `VendorEntry`
    private static func decode(_ data: Data) throws -> WebProviderCatalog {
        let root = try JSONDecoder().decode(RootDTO.self, from: data)
        let map: [String: VendorEntry] = Dictionary(uniqueKeysWithValues:
            root.vendors.compactMap { dto in
                guard let selector = dto.selectors.modelDropdown, !selector.isEmpty else { return nil }
                return (dto.id, VendorEntry(id: dto.id, models: dto.models ?? [], input: dto.selectors.input, sendButton: dto.selectors.sendButton, responseContainer: dto.selectors.responseContainer, stopButton: dto.selectors.stopButton, modelDropdown: selector, effortDropdown: dto.selectors.effortDropdown, modelButton: dto.selectors.modelButton, modelItem: dto.selectors.modelItem, newChatTexts: dto.selectors.newChatTexts, newChatSelector: dto.selectors.newChatSelector, modeSelect: dto.selectors.modeSelect, thinkingSelect: dto.selectors.thinkingSelect, effortItem: dto.selectors.effortItem, modeItem: dto.selectors.modeItem))
            })
        let logins: [String: String] = Dictionary(uniqueKeysWithValues:
            root.vendors.compactMap { dto in
                guard let login = dto.loginURL, !login.isEmpty else { return nil }
                return (dto.id, login)
            })
        return WebProviderCatalog(entries: map, loginURLs: logins)
    }

    /// - Input: нет.
    /// - Output: каталог из первого найденного JSON-ресурса.
    /// - What: ищет web_providers_catalog.json в бандле агента и main bundle.
    /// - Dependencies: `AgentResourceCatalog`, `Bundle.main`, `JSONDecoder`.
    package static func loadBundled() throws -> WebProviderCatalog {
        let bundleURLs = [
            AgentResourceCatalog.locateResource(named: "web_providers_catalog", ext: "json", preferred: AgentResourceCatalog.catalogBundle),
            Bundle.main.url(forResource: "web_providers_catalog", withExtension: "json"),
        ]
        for u in bundleURLs.compactMap({ $0 }) {
            guard let data = try? Data(contentsOf: u) else { continue }
            return try decode(data)
        }
        // Fallback for tests (SPM resources live in the repo source tree).
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(),
        ]
        for base in candidates {
            let url = base.appendingPathComponent("myCoder/Sources/Storage/Resources/Catalog/web_providers_catalog.json")
            guard let data = try? Data(contentsOf: url) else { continue }
            return try decode(data)
        }
        throw NSError(domain: "WebProviderCatalog", code: 1, userInfo: [NSLocalizedDescriptionKey: "web_providers_catalog.json not found in bundle or repo"])
    }

    /// - Input: `vendorID` — id вендора.
    /// - Output: запись вендора или nil.
    /// - What: ищет вендора в таблице `entries`.
    /// - Dependencies: `entries`, `VendorEntry`.
    package func selectors(for vendorID: String) -> VendorEntry? {
        entries[vendorID]
    }

    /// Catalog model lists (from live site inspection). Empty when a vendor
    /// provides no stable list (e.g. ChatGPT — models change frequently).
    /// - Input: `vendorID` — String
    /// - Output: [String]
    /// - What: Catalog model lists (from live site inspection). Empty when a vendor provides no stable list (e.g. ChatGPT — models change frequently).
    /// - Dependencies: нет
    package func models(for vendorID: String) -> [String] {
        entries[vendorID]?.models ?? []
    }

    /// Login page URL for a vendor from the catalog; nil falls back to the
    /// vendor's chat URL in the caller.
    /// - Input: `vendorID` — String
    /// - Output: String?
    /// - What: Login page URL for a vendor from the catalog; nil falls back to the vendor's chat URL in the caller.
    /// - Dependencies: нет
    package func loginURL(for vendorID: String) -> String? {
        loginURLs[vendorID]
    }

    private let loginURLs: [String: String]
}
