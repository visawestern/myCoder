import Foundation

import MyCoderCore
import MyCoderStorage
/// Web-chat vendor supported for browser/cookie-based free-model access
/// (plan Раздел 12 Блок 1). Selectors/URLs live in `web_providers_catalog.json`
/// so a site redesign is fixed by data, not code.
package enum WebChatVendor: String, Codable, CaseIterable, Identifiable {
    case kimi
    case qwen
    case chatgpt
    case claude
    case custom

    package var id: String { rawValue }

    package var displayName: String {
        switch self {
        case .kimi: return "Kimi"
        case .qwen: return "Qwen"
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .custom: return "Custom Web Chat"
        }
    }

    package var defaultChatURL: String {
        switch self {
        case .kimi: return "https://www.kimi.ai/"
        case .qwen: return "https://chat.qwen.ai/"
        case .chatgpt: return "https://chatgpt.com/"
        case .claude: return "https://claude.ai/new"
        case .custom: return ""
        }
    }

    /// Models from catalog data (`web_providers_catalog.json`), never hardcoded
    /// in code. Empty when a vendor has no stable list (e.g. ChatGPT — models
    /// change frequently) until live discovery fills them in.
    package var defaultModels: [String] {
        (try? WebProviderCatalog.loadBundled().models(for: id)) ?? []
    }
}

/// Effort/thinking level mapped to each vendor's toggle (plan Блок 1 п.6).
package enum WebEffort: String, Codable, CaseIterable, Identifiable, Equatable {
    case low, medium, high
    package var id: String { rawValue }

    /// Display name for UI.
    package var displayName: String {
        switch self {
        case .low: return L.t(AppLocalizationKey.locEffortLow)
        case .medium: return L.t(AppLocalizationKey.locEffortMedium)
        case .high: return L.t(AppLocalizationKey.locEffortHigh)
        }
    }

    /// Map a label string to a WebEffort.
    /// - Input: `label` — String
    /// - Output: WebEffort?
    /// - What: Map a label string to a WebEffort.
    /// - Dependencies: `WebEffort`
    package static func fromLabel(_ label: String) -> WebEffort? {
        let lower = label.lowercased()
        if lower.contains("low") || lower.contains("fast") || lower.contains("quick") || lower.contains("низк") || lower.contains("быстр") || lower.contains("快") || lower.contains("快速") || lower.contains("低") { return .low }
        if lower.contains("medium") || lower.contains("standard") || lower.contains("balanced") || lower.contains("default") || lower.contains("средн") || lower.contains("авто") || lower.contains("自动") || lower.contains("auto") || lower.contains("标准") || lower.contains("中") { return .medium }
        if lower.contains("high") || lower.contains("deep") || lower.contains("reasoning") || lower.contains("thinking") || lower.contains("высок") || lower.contains("глубок") || lower.contains("мышлен") || lower.contains("深度") || lower.contains("推理") || lower.contains("高") || lower.contains("深思") { return .high }
        return nil
    }
}

/// How the browser session is driven (plan Блок 1 п.4).
package enum WebTransport: String, Codable, CaseIterable, Identifiable {
    /// A dedicated managed browser under Playwright MCP control.
    case playwrightMCP
    /// Reuse the user's already-logged-in Chrome via CDP + its cookies.
    case cdpCookies
    package var id: String { rawValue }
}

package enum WebDiscoveryStatus: String, Codable, Equatable, Hashable {
    case active
    case inactive
    case unsupported
    case notDetected
    case error
}

/// Full configuration of a web-chat provider (plan Раздел 12 Блок 1 п.4).
/// A web provider model with its capabilities and available modes.
package struct WebProviderModel: Codable, Equatable, Identifiable, Hashable {
    package var id: String { name }
    package var name: String
    package let description: String?
    package var availableModes: [String]      // ["auto", "think", "fast", "image"]
    package var availableEfforts: [WebEffort]
    package var parameterProfile: WebModelParameterProfile
    package var supportsImageGeneration: Bool
    package var supportsDeepResearch: Bool
    package var supportsWebDev: Bool
    package var discoveryStatus: WebDiscoveryStatus
    package var isLiveDiscovered: Bool
    package var isSelectable: Bool
    package var discoveryMessage: String?

    package init(name: String, description: String? = nil, availableModes: [String] = [],
         availableEfforts: [WebEffort] = [],
         parameterProfile: WebModelParameterProfile = WebModelParameterProfile(),
         supportsImageGeneration: Bool = false, supportsDeepResearch: Bool = false,
         supportsWebDev: Bool = false,
         discoveryStatus: WebDiscoveryStatus = .notDetected,
         isLiveDiscovered: Bool = false,
         isSelectable: Bool = true,
         discoveryMessage: String? = nil) {
        self.name = name
        self.description = description
        self.availableModes = availableModes
        self.availableEfforts = availableEfforts
        self.parameterProfile = parameterProfile
        self.supportsImageGeneration = supportsImageGeneration
        self.supportsDeepResearch = supportsDeepResearch
        self.supportsWebDev = supportsWebDev
        self.discoveryStatus = discoveryStatus
        self.isLiveDiscovered = isLiveDiscovered
        self.isSelectable = isSelectable
        self.discoveryMessage = discoveryMessage
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, availableModes, availableEfforts, parameterProfile
        case supportsImageGeneration, supportsDeepResearch, supportsWebDev
        case discoveryStatus, isLiveDiscovered, isSelectable, discoveryMessage
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        availableModes = try container.decodeIfPresent([String].self, forKey: .availableModes) ?? []
        availableEfforts = try container.decodeIfPresent([WebEffort].self, forKey: .availableEfforts) ?? []
        parameterProfile = try container.decodeIfPresent(WebModelParameterProfile.self, forKey: .parameterProfile) ?? WebModelParameterProfile()
        supportsImageGeneration = try container.decodeIfPresent(Bool.self, forKey: .supportsImageGeneration) ?? false
        supportsDeepResearch = try container.decodeIfPresent(Bool.self, forKey: .supportsDeepResearch) ?? false
        supportsWebDev = try container.decodeIfPresent(Bool.self, forKey: .supportsWebDev) ?? false
        discoveryStatus = try container.decodeIfPresent(WebDiscoveryStatus.self, forKey: .discoveryStatus) ?? .notDetected
        isLiveDiscovered = try container.decodeIfPresent(Bool.self, forKey: .isLiveDiscovered) ?? false
        isSelectable = try container.decodeIfPresent(Bool.self, forKey: .isSelectable) ?? true
        discoveryMessage = try container.decodeIfPresent(String.self, forKey: .discoveryMessage)
    }
}

/// A feature mode available for a web provider (e.g. Deep Research, Create Image).
package struct FeatureMode: Codable, Equatable, Identifiable, Hashable {
    package var id: String { name }
    package let name: String
    package let icon: String?
    package let isEnabled: Bool

    package init(name: String, icon: String? = nil, isEnabled: Bool = true) {
        self.name = name
        self.icon = icon
        self.isEnabled = isEnabled
    }

}

package struct WebProviderConfig: Identifiable, Codable, Equatable {
    package let id: String
    package var vendor: WebChatVendor
    package var displayName: String
    package var transport: WebTransport
    package var chatURL: String
    package var cookieStorePath: String?
    package var systemPrompt: String
    package var selectedModel: String
    package var effort: WebEffort
    /// Delay between browser actions (anti-captcha/anti-ban), milliseconds.
    package var toolCallDelayMs: Int
    /// Keep-alive ping interval to prevent session drop, seconds.
    package var sessionKeepAliveSec: Int
    package var autoLogin: Bool
    package var headless: Bool
    /// Max tool-loop iterations per user message (anti-runaway).
    package var maxToolIterations: Int
    /// Legacy persisted field retained only for decoding older configurations.
    /// It is no longer shown or used as a runtime gate.
    package var acknowledgedToS: Bool
    /// Real models parsed from the vendor's web UI model dropdown (plan Раздел
    /// 13 п.4). Empty until the driver discovers them; never hardcoded guesses.
    package var discoveredModels: [WebProviderModel]
    /// Manually added model names (not auto-detected).
    package var manuallyAddedModels: [String]
    /// Discovered effort/thinking levels from the vendor's web UI (plan Раздел 13 п.4).
    /// Empty until the driver discovers them.
    package var discoveredEffortLevels: [WebEffort]
    /// Discovered feature modes (Deep Research, Create Image, etc).
    package var discoveredFeatureModes: [FeatureMode]
    /// CSS/XPath selector for the effort/thinking/reasoning dropdown (plan Раздел 13 п.4).
    /// If present, the driver will use this to discover/change effort levels.
    package var effortDropdown: String?
    /// User-picked CSS selector for the model dropdown (element picker).
    /// Overrides catalog selector when set.
    package var customModelSelector: String?
    /// Когда вход в этот сайт последний раз подтверждён живой проверкой
    /// страницы AntiBrowser. nil — вход не подтверждён. Файлы cookie больше
    /// не создаются: постоянный профиль AntiBrowser хранит сессию сам.
    package var loginConfirmedAt: Date?

    package init(id: String = UUID().uuidString,
         vendor: WebChatVendor,
         displayName: String? = nil,
         transport: WebTransport = .playwrightMCP,
         chatURL: String? = nil,
         cookieStorePath: String? = nil,
         systemPrompt: String = "",
         selectedModel: String? = nil,
         effort: WebEffort = .medium,
         toolCallDelayMs: Int = 800,
         sessionKeepAliveSec: Int = 120,
         autoLogin: Bool = false,
         headless: Bool = false,
         maxToolIterations: Int = 25,
         acknowledgedToS: Bool = false,
         discoveredModels: [WebProviderModel] = [],
         manuallyAddedModels: [String] = [],
         discoveredEffortLevels: [WebEffort] = [],
         discoveredFeatureModes: [FeatureMode] = [],
         effortDropdown: String? = nil,
         customModelSelector: String? = nil,
         loginConfirmedAt: Date? = nil) {
        self.id = id
        self.vendor = vendor
        self.displayName = displayName ?? vendor.displayName
        self.transport = transport
        self.chatURL = chatURL ?? vendor.defaultChatURL
        self.cookieStorePath = cookieStorePath
        self.systemPrompt = systemPrompt
         self.selectedModel = selectedModel ?? ""
        self.effort = effort
        self.toolCallDelayMs = toolCallDelayMs
        self.sessionKeepAliveSec = sessionKeepAliveSec
        self.autoLogin = autoLogin
        self.headless = headless
        self.maxToolIterations = maxToolIterations
        self.acknowledgedToS = acknowledgedToS
        self.discoveredModels = discoveredModels
        self.manuallyAddedModels = manuallyAddedModels
        self.discoveredEffortLevels = discoveredEffortLevels
        self.discoveredFeatureModes = discoveredFeatureModes
        self.effortDropdown = effortDropdown
        self.customModelSelector = customModelSelector
        self.loginConfirmedAt = loginConfirmedAt
    }

    /// A web provider's runtime readiness is determined by its captured session,
    /// live discovery and browser page state. The legacy ToS field is ignored.
    package var isReady: Bool { true }

    /// The live effort capability of the selected model. An empty result means
    /// the provider exposed no thinking/effort control for that model.
    /// - Input: `modelID` — String
    /// - Output: [WebEffort]
    /// - What: The live effort capability of the selected model. An empty result means the provider exposed no thinking/effort control for that model.
    /// - Dependencies: `WebEffort`
    package func efforts(for modelID: String) -> [WebEffort] {
        discoveredModels.first(where: { $0.name == modelID })?.availableEfforts ?? []
    }

    /// All models: auto-detected + explicitly configured. Vendor catalog data is
    /// intentionally not included because it goes stale independently of login.
    package var allModels: [String] {
        var names = discoveredModels.filter(\.isSelectable).map { $0.name }
        names.append(contentsOf: manuallyAddedModels)
        return Array(Set(names)).sorted()
    }

    /// Add a custom model name to the provider's model list.
    /// No-op if the name is empty or already present (dedup by exact match).
    /// - Input: `name` — String
    /// - Output: нет
    /// - What: Add a custom model name to the provider's model list. No-op if the name is empty or already present (dedup by exact match).
    /// - Dependencies: нет
    package mutating func addCustomModel(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !allModels.contains(trimmed) else { return }
        manuallyAddedModels.append(trimmed)
    }

    /// Remove a custom model from the provider's model list.
    /// - Input: `name` — String
    /// - Output: нет
    /// - What: Remove a custom model from the provider's model list.
    /// - Dependencies: нет
    package mutating func removeCustomModel(_ name: String) {
        manuallyAddedModels.removeAll { $0 == name }
    }
}

/// Persistence for web providers (plan Раздел 12 Блок 1 п.7).
package enum WebProviderStore {
    package static let storageKey = "com.mycoder.webProviders"

    /// Audit 2026-09-10: `load()` runs on EVERY SwiftUI body evaluation
    /// (send readiness, provider menus, status dot, API info) and each call
    /// redo JSON decode + per-model regex validation + a write-back check.
    /// With a ticking parent that is enough to saturate the main thread and
    /// starve MainActor API work. Cache the STANDARD-domain result briefly;
    /// explicit `defaults` suites (unit tests) always read through. `save()`
    /// invalidates, so writes are visible immediately.
    private static let cacheTTL: TimeInterval = 2
    private static let cacheLock = NSLock()
    private static var cachedStandard: (at: Date, value: [WebProviderConfig])?

    /// - Input: список провайдеров и defaults.
    /// - Output: нет.
    /// - What: кодирует в JSON, пишет в defaults и обновляет кэш стандартного хранилища.
    /// - Dependencies: `JSONEncoder`, `storageKey`, `cacheLock`, `cachedStandard`.
    package static func save(_ providers: [WebProviderConfig], defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(providers) {
            defaults.set(data, forKey: storageKey)
        }
        if defaults == UserDefaults.standard {
            cacheLock.lock()
            cachedStandard = nil
            cacheLock.unlock()
        }
        NotificationCenter.default.post(name: .providersChanged, object: nil)
    }

    /// - Input: `defaults`.
    /// - Output: сохранённые провайдеры (с кэшем для standard) или [].
    /// - What: отдаёт кэш в пределах TTL, иначе декодирует JSON.
    /// - Dependencies: `cacheLock`, `cachedStandard`, `cacheTTL`, `JSONDecoder`, `storageKey`.
    package static func load(defaults: UserDefaults = .standard) -> [WebProviderConfig] {
        if defaults == UserDefaults.standard {
            cacheLock.lock()
            let hit = cachedStandard
            cacheLock.unlock()
            if let hit, Date().timeIntervalSince(hit.at) < cacheTTL {
                return hit.value
            }
        }
        guard let data = defaults.data(forKey: storageKey),
              let providers = try? JSONDecoder().decode([WebProviderConfig].self, from: data) else {
            return []
        }
        let sanitized = providers.map(sanitize)
        if let sanitizedData = try? JSONEncoder().encode(sanitized), sanitizedData != data {
            defaults.set(sanitizedData, forKey: storageKey)
        }
        if defaults == UserDefaults.standard {
            cacheLock.lock()
            cachedStandard = (at: Date(), value: sanitized)
            cacheLock.unlock()
        }
        return sanitized
    }

    /// Removes stale UI labels from catalogs persisted by older discovery
    /// versions. Only scraped `discoveredModels` go through the DOM-label
    /// validator; explicit `manuallyAddedModels` and the stored selection are
    /// user data and are preserved. An out-of-list selected model falls back
    /// to the first known model only when the list is non-empty.
    /// - Input: `config` — WebProviderConfig
    /// - Output: WebProviderConfig
    /// - What: Removes stale UI labels from catalogs persisted by older discovery versions. Only scraped `discoveredModels` go through the DOM-label validator; explicit `manuallyAddedModels` and the stored selection are user data and are preserved. An out-of-list selected model falls back to the first known model only when the list is non-empty.
    /// - Dependencies: `WebProviderConfig`, `WebModelListParser.normalize`
    package static func sanitize(_ config: WebProviderConfig) -> WebProviderConfig {
        var updated = config
        var seen = Set<String>()
        updated.discoveredModels = config.discoveredModels.compactMap { original in
            guard let normalized = WebModelListParser.normalize(original.name, vendor: config.vendor),
                  seen.insert(normalized.lowercased()).inserted else { return nil }
            var model = original
            model.name = normalized
            return model
        }
        // Manually added models are explicit user input, NOT scraped DOM text:
        // they must survive verbatim (trimmed, deduped). Running them through
        // the scraped-label validator drops legitimate names like
        // "another-model" that carry no version digit.
        var seenManual = Set<String>()
        updated.manuallyAddedModels = config.manuallyAddedModels.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 80,
                  seenManual.insert(trimmed).inserted else { return nil }
            return trimmed
        }
        updated.discoveredEffortLevels = Array(Set(updated.discoveredModels.flatMap(\.availableEfforts)))
            .sorted { $0.rawValue < $1.rawValue }
        if !updated.allModels.contains(updated.selectedModel) {
            // Fall back only when there is something to fall back to. With an
            // empty list there is no valid alternative, so the stored explicit
            // selection is preserved instead of being destroyed.
            if let first = updated.allModels.first {
                updated.selectedModel = first
            }
        }
        return updated
    }

    /// - Input: `config`; `providers`.
    /// - Output: список с заменённым или добавленным провайдером.
    /// - What: заменяет по id, иначе добавляет в конец.
    /// - Dependencies: `WebProviderConfig`.
    package static func upsert(_ config: WebProviderConfig, in providers: [WebProviderConfig]) -> [WebProviderConfig] {
        var result = providers
        if let idx = result.firstIndex(where: { $0.id == config.id }) {
            result[idx] = config
        } else {
            result.append(config)
        }
        return result
    }
}


