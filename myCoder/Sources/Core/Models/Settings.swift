import Foundation

/// Equatable нужен тестам backup-store: байт-сравнение JSON ненадёжно
/// (NSDictionary не гарантирует порядок ключей — проверено 2026-11-19).
package struct AppSettings: Codable, Equatable {
    package enum Theme: String, Codable {
        case dark, light
    }
    
    /// Уровень файловых логов: Info — обычные события и ошибки,
    /// Debug — дополнительно шумная потоковая диагностика (аудит 5.2).
    package enum LogLevel: String, Codable, CaseIterable {
        case info = "Info"
        case debug = "Debug"
    }

    package enum Zoom: String, Codable, CaseIterable {
        case smaller = "Smaller"
        case `default` = "Default"
        case larger = "Larger"
        
        package var scale: CGFloat { fontScale }

        package var fontScale: CGFloat {
            switch self {
            case .smaller: return 0.85
            case .default: return 1.0
            case .larger: return 1.15
            }
        }
    }
    
    package var theme: Theme
    package var language: String
    package var zoom: Zoom
    package var showLineNumbers: Bool
    package var wrapLongLines: Bool
    package var codeFontSize: Int
    package var inheritTerminalProfile: Bool
    package var terminalFont: String
    package var httpProxy: String
    package var lightCodeTheme: String
    package var darkCodeTheme: String
    package var indexNewFolders: Bool
    package var indexRepositories: Bool
    package var logLevel: LogLevel
    /// Режим вопросов пользователю: «спроси при неопределённости» или
    /// «работай автономно» — взаимоисключающие наборы правил (книга, п. 1.7).
    package var interactionMode: PromptInteractionMode
    /// Диагностика SSE и агентского цикла в ~/.mycoder/logs/diagnostics
    /// с ротацией (книга, п. 5.3). По умолчанию выключена.
    package var diagnosticsEnabled: Bool
    /// Через сколько минут тишины в SSE-потоке показать карточку
    /// «соединение молчит» (п. 1.3). По умолчанию 10 минут.
    package var streamSilenceMinutes: Int
    /// Orchestrator intake limits. Optional so settings saved by an older
    /// build still decode (a non-optional field would fail the whole decode
    /// and silently reset every user setting).
    package var expectedTaskMaxParallel: Int?
    package var expectedTaskMaxPerChat: Int?
    package var expectedTaskVerifyRequired: Bool?
    /// Parallel workers write in isolated git worktrees. Off by default:
    /// the flag is checked at the launch point, not only in the UI.
    package var workerWorktreesEnabled: Bool?
    
    private static let userDefaultsKey = "com.mycoder.settings"
    /// Where unreadable saved settings are kept instead of being lost.
    package static let unreadableBackupKey = "com.mycoder.settings.unreadable"
    
    package init() {
        self.theme = .dark
        self.language = "English"
        self.zoom = .default
        self.showLineNumbers = true
        self.wrapLongLines = true
        self.codeFontSize = 12
        self.inheritTerminalProfile = true
        self.terminalFont = ""
        self.httpProxy = ""
        self.lightCodeTheme = "GitHub Light"
        self.darkCodeTheme = "GitHub Dark"
        self.indexNewFolders = true
        self.indexRepositories = true
        self.logLevel = .info
        self.interactionMode = .askWhenUncertain
        self.diagnosticsEnabled = false
        self.streamSilenceMinutes = 10
        self.expectedTaskMaxParallel = nil
        self.expectedTaskMaxPerChat = nil
        self.expectedTaskVerifyRequired = nil
        self.workerWorktreesEnabled = nil
    }
    
    /// - Input: нет.
    /// - Output: настройки из UserDefaults.standard.
    /// - What: делегирует перегрузке с `.standard`.
    /// - Dependencies: `load(from:)`.
    package static func load() -> AppSettings {
        load(from: .standard)
    }

    /// Load from an injected defaults domain (tests use a dedicated suite so
    /// parallel test runs never race on the shared `.standard` domain).
    /// - Input: `defaults` — UserDefaults
    /// - Output: AppSettings
    /// - What: Load from an injected defaults domain (tests use a dedicated suite so parallel test runs never race on the shared `.standard` domain).
    /// - Dependencies: `UserDefaults`, `AppSettings`, `JSONDecoder`, `AppSettings.self`
    package static func load(from defaults: UserDefaults) -> AppSettings {
        load(storage: .userDefaults(defaults))
    }

    /// - Input: explicit settings byte owner.
    /// - Output: decoded settings or normal defaults.
    /// - What: preserve original unreadable bytes at the existing backup key before returning defaults.
    /// - Dependencies: JSONDecoder and RawSettingsDataAccess.
    package static func load(storage: RawSettingsDataAccess) -> AppSettings {
        guard let data = storage.data(forKey: userDefaultsKey) else { return AppSettings() }
        guard let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { // best-effort: malformed settings are backed up verbatim before returning defaults.
            // Not a settings object at all: keep the bytes before the next
            // save overwrites them with defaults (audit 2026-12-11, F56).
            storage.set(data, forKey: unreadableBackupKey)
            return AppSettings()
        }
        return settings
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: сохраняет настройки в стандартный UserDefaults.
    /// - Dependencies: `save(to:)`.
    package func save() {
        save(to: .standard)
    }

    /// Save to an injected defaults domain (see load(from:)).
    /// - Input: `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Save to an injected defaults domain (see load(from:)).
    /// - Dependencies: `UserDefaults`, `JSONEncoder`
    package func save(to defaults: UserDefaults) {
        save(storage: .userDefaults(defaults))
    }

    /// - Input: explicit settings byte owner.
    /// - Output: none.
    /// - What: write the same encoded settings under the existing key.
    /// - Dependencies: JSONEncoder and RawSettingsDataAccess.
    package func save(storage: RawSettingsDataAccess) {
        if let data = try? JSONEncoder().encode(self) { // best-effort: failed encoding leaves the existing settings bytes untouched.
            storage.set(data, forKey: Self.userDefaultsKey)
        }
    }
}

/// Field-by-field decoding (audit 2026-12-11, F56): one field that a newer
/// or older build wrote differently (an unknown theme, a renamed type) used to
/// fail the whole decode and reset every setting. Now only that field falls
/// back to its default.
extension AppSettings {
    /// - Input: a decoder holding saved settings.
    /// - Output: settings; unreadable or missing fields keep their defaults.
    /// - What: decodes each field on its own.
    /// - Dependencies: `field(_:_:_:)`.
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var settings = AppSettings()
        settings.theme = Self.field(container, .theme, settings.theme)
        settings.language = Self.field(container, .language, settings.language)
        settings.zoom = Self.field(container, .zoom, settings.zoom)
        settings.showLineNumbers = Self.field(container, .showLineNumbers, settings.showLineNumbers)
        settings.wrapLongLines = Self.field(container, .wrapLongLines, settings.wrapLongLines)
        settings.codeFontSize = Self.field(container, .codeFontSize, settings.codeFontSize)
        settings.inheritTerminalProfile = Self.field(container, .inheritTerminalProfile, settings.inheritTerminalProfile)
        settings.terminalFont = Self.field(container, .terminalFont, settings.terminalFont)
        settings.httpProxy = Self.field(container, .httpProxy, settings.httpProxy)
        settings.lightCodeTheme = Self.field(container, .lightCodeTheme, settings.lightCodeTheme)
        settings.darkCodeTheme = Self.field(container, .darkCodeTheme, settings.darkCodeTheme)
        settings.indexNewFolders = Self.field(container, .indexNewFolders, settings.indexNewFolders)
        settings.indexRepositories = Self.field(container, .indexRepositories, settings.indexRepositories)
        settings.logLevel = Self.field(container, .logLevel, settings.logLevel)
        settings.interactionMode = Self.field(container, .interactionMode, settings.interactionMode)
        settings.diagnosticsEnabled = Self.field(container, .diagnosticsEnabled, settings.diagnosticsEnabled)
        settings.streamSilenceMinutes = Self.field(container, .streamSilenceMinutes, settings.streamSilenceMinutes)
        settings.expectedTaskMaxParallel = Self.field(container, .expectedTaskMaxParallel, settings.expectedTaskMaxParallel)
        settings.expectedTaskMaxPerChat = Self.field(container, .expectedTaskMaxPerChat, settings.expectedTaskMaxPerChat)
        settings.expectedTaskVerifyRequired = Self.field(container, .expectedTaskVerifyRequired, settings.expectedTaskVerifyRequired)
        settings.workerWorktreesEnabled = Self.field(container, .workerWorktreesEnabled, settings.workerWorktreesEnabled)
        self = settings
    }

    /// - Input: the container, a key, the default value.
    /// - Output: the saved value, or the default when it is missing or unreadable.
    /// - What: tolerant decoding of one field.
    /// - Dependencies: none.
    private static func field<T: Decodable>(_ container: KeyedDecodingContainer<CodingKeys>,
                                            _ key: CodingKeys,
                                            _ fallback: T) -> T {
        (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

package struct CustomProvider: Identifiable, Codable, Sendable {
    package let id: String
    package var name: String
    package var type: ProviderType
    package var baseURL: String
    package var apiKey: String
    package var isEnabled: Bool
    package var models: [String]
    package var supportsTools: Bool
    package var acpEnabled: Bool
    package var requiresAPIKey: Bool
    /// Model ids added by hand (added, cloned, or rename targets). They
    /// survive a catalog refresh: the fetched list is merged with these.
    package var customModels: [String]
    /// Discovered ids the user removed or renamed away; a refresh must not
    /// resurrect them.
    package var hiddenModels: [String]
    /// Provider-wide request limit (requests per 60 s window) across ALL chats
    /// and API keys. 0 = no limit (default). Enforced by `QuotaGate`.
    package var requestLimitPerMinute: Int
    /// Provider-wide token quota per 60 s window (e.g. Google ~250k
    /// tokens/min). 0 = no quota (default).
    package var tokenQuotaPerMinute: Int
    /// Per-API-key request limit inside the key pool (0 = no limit per key).
    package var apiKeyLimitPerMinute: Int
    /// Максимум токенов ответа по умолчанию для всех моделей провайдера
    /// (0 = не задан). Книга улучшений, п. 1.1.
    package var defaultMaxTokens: Int
    /// Лимит вывода, объявленный в ответе `/models` для конкретной модели.
    package var discoveredMaxOutputTokens: [String: Int]

    package init(
        id: String = UUID().uuidString,
        name: String,
        type: ProviderType,
        baseURL: String,
        apiKey: String = "",
        isEnabled: Bool = true,
        models: [String] = [],
        supportsTools: Bool = true,
        acpEnabled: Bool = false,
        requiresAPIKey: Bool = true,
        customModels: [String] = [],
        hiddenModels: [String] = [],
        requestLimitPerMinute: Int = 0,
        tokenQuotaPerMinute: Int = 0,
        apiKeyLimitPerMinute: Int = 0,
        defaultMaxTokens: Int = 0,
        discoveredMaxOutputTokens: [String: Int] = [:]
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.isEnabled = isEnabled
        self.models = models
        self.supportsTools = supportsTools
        self.acpEnabled = acpEnabled
        self.requiresAPIKey = requiresAPIKey
        self.customModels = customModels
        self.hiddenModels = hiddenModels
        self.requestLimitPerMinute = requestLimitPerMinute
        self.tokenQuotaPerMinute = tokenQuotaPerMinute
        self.apiKeyLimitPerMinute = apiKeyLimitPerMinute
        self.defaultMaxTokens = defaultMaxTokens
        self.discoveredMaxOutputTokens = discoveredMaxOutputTokens
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        type = try container.decode(ProviderType.self, forKey: .type)
        baseURL = try container.decode(String.self, forKey: .baseURL)
        apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        models = try container.decodeIfPresent([String].self, forKey: .models) ?? []
        supportsTools = try container.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? true
        acpEnabled = try container.decodeIfPresent(Bool.self, forKey: .acpEnabled) ?? false
        requiresAPIKey = try container.decodeIfPresent(Bool.self, forKey: .requiresAPIKey) ?? true
        customModels = try container.decodeIfPresent([String].self, forKey: .customModels) ?? []
        hiddenModels = try container.decodeIfPresent([String].self, forKey: .hiddenModels) ?? []
        requestLimitPerMinute = try container.decodeIfPresent(Int.self, forKey: .requestLimitPerMinute) ?? 0
        tokenQuotaPerMinute = try container.decodeIfPresent(Int.self, forKey: .tokenQuotaPerMinute) ?? 0
        apiKeyLimitPerMinute = try container.decodeIfPresent(Int.self, forKey: .apiKeyLimitPerMinute) ?? 0
        defaultMaxTokens = try container.decodeIfPresent(Int.self, forKey: .defaultMaxTokens) ?? 0
        discoveredMaxOutputTokens = try container.decodeIfPresent([String: Int].self, forKey: .discoveredMaxOutputTokens) ?? [:]
    }
}

extension CustomProvider {
    /// One list entry that may fail to decode on its own.
    private struct LossyEntry: Decodable {
        private struct ArchivedHeader: Decodable {
            let id: String
            let type: ProviderType
        }
        package let provider: CustomProvider?

        /// - Input: a decoder for one saved provider.
        /// - Output: the provider, or nil when that entry is unreadable.
        /// - What: isolates a bad entry from the rest of the list.
        /// - Dependencies: `CustomProvider.init(from:)`.
        package init(from decoder: Decoder) throws {
            if let full = try? CustomProvider(from: decoder) {
                provider = full
            } else if let header = try? ArchivedHeader(from: decoder), !header.type.supportsDirectAPI {
                // Known archived type with incompatible old fields: keep a typed, unsendable ID.
                // Its original JSON is preserved on disk; no credential or endpoint is invented.
                provider = CustomProvider(id: header.id, name: header.id, type: header.type,
                                          baseURL: "", isEnabled: false, supportsTools: false)
            } else {
                provider = nil
            }
        }
    }

    /// - Input: saved JSON for the provider list.
    /// - Output: the readable providers and how many entries were dropped,
    ///   or nil when the data is not a list at all.
    /// - What: one unreadable provider no longer empties the whole list
    ///   (audit 2026-12-11, F56).
    /// - Dependencies: JSONDecoder.
    package static func decodeList(_ data: Data) -> (providers: [CustomProvider], dropped: Int)? {
        guard let entries = try? JSONDecoder().decode([LossyEntry].self, from: data) else { return nil }
        let providers = entries.compactMap(\.provider)
        return (providers, entries.count - providers.count)
    }
}

/// Merge rule for a custom provider's model list: the catalog fetched from
/// the server and the user's manual entries (customModels) are unioned, then
/// everything the user removed or renamed away (hiddenModels) is dropped.
/// Renames therefore survive a refresh instead of being reverted by it.
package enum CustomModelListLogic {
    /// - Input: провайдер и найденные модели.
    /// - Output: объединённый список без дублей и скрытых.
    /// - What: склеивает discovered с customModels, фильтруя пустые/повторные/hidden.
    /// - Dependencies: `CustomProvider`.
    package static func mergedModels(provider: CustomProvider, discovered: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in discovered + provider.customModels {
            guard !entry.isEmpty, !seen.contains(entry), !provider.hiddenModels.contains(entry) else { continue }
            seen.insert(entry)
            result.append(entry)
        }
        return result.sorted()
    }
}

package enum ProviderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI = "OpenAI Compatible"
    case openRouter = "OpenRouter"
    case openModel = "OpenModel"
    case openCodeZen = "OpenCode Zen"
    case ollama = "Ollama"
    case anthropic = "Anthropic"
    case google = "Google AI"
    case mistral = "Mistral"
    case groq = "Groq"
    case deepseek = "DeepSeek"
    case omni = "OmniRouter"
    case nvidia = "NVIDIA"
    case acp = "ACP (Agent Coder Protocol)"

    /// Legacy tags remain Codable for saved configurations, never selectable.
    package var supportsDirectAPI: Bool { self != .ollama && self != .openCodeZen }
    package static let selectableTypes = allCases.filter(\.supportsDirectAPI)
    
    package var id: String { rawValue }
    
    package var icon: String {
        switch self {
        case .openAI: return "cpu"
        case .openRouter: return "arrow.triangle.branch"
        case .openModel: return "globe.americas.fill"
        case .openCodeZen: return "sparkles"
        case .ollama: return "desktopcomputer"
        case .anthropic: return "brain.head.profile"
        case .google: return "globe"
        case .mistral: return "wind"
        case .groq: return "bolt.fill"
        case .deepseek: return "waveform.path.ecg"
        case .omni: return "arrow.triangle.merge"
        case .nvidia: return "memorychip"
        case .acp: return "terminal.fill"
        }
    }
    
    package var defaultURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .openModel: return "https://api.openmodel.ai/v1"
        case .openCodeZen: return ""
        case .ollama: return ""
        case .anthropic: return "https://api.anthropic.com/v1"
        case .google: return "https://generativelanguage.googleapis.com/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .omni: return "https://api.omnirouter.app/v1"
        case .nvidia: return "https://integrate.api.nvidia.com/v1"
        case .acp: return "http://localhost:8080/acp/v1"
        }
    }
    
    /// API endpoint type - determines how requests are formatted
    package var endpointType: EndpointType {
        switch self {
        case .openRouter:
            return .openRouter
        case .omni:
            return .omniRouter
        case .acp:
            return .agentCodeProtocol
        default:
            return .openAI
        }
    }
    
    /// Human-readable description of how this provider's API works
    package var endpointDescription: String {
        switch endpointType {
        case .openAI:
            return "OpenAI-compatible API (chat/completions endpoint)"
        case .openRouter:
            return "OpenRouter API with model routing and fallbacks"
        case .omniRouter:
            return "OmniRouter API with fine-grained model selection"
        case .agentCodeProtocol:
            return "ACP (Agent Coder Protocol) for autonomous coding tasks"
        }
    }
}

/// API endpoint type for different provider behaviors
package enum EndpointType: String, Codable, CaseIterable {
    case openAI = "openai"
    case openRouter = "openrouter"
    case omniRouter = "omni"
    case agentCodeProtocol = "acp"
}

package enum AccessLevel: String, CaseIterable, Identifiable {
    case askBeforeChanges = "Ask before changes"
    case editAutomatically = "Edit automatically"
    case fullAccess = "Full access"

    package var id: String { rawValue }

    /// Localized display name (used in UI menus).
    package var displayName: String {
        switch self {
        case .askBeforeChanges: return L.t(AppLocalizationKey.locAccessAskBefore)
        case .editAutomatically: return L.t(AppLocalizationKey.locAccessEditAuto)
        case .fullAccess: return L.t(AppLocalizationKey.locAccessFull)
        }
    }

    /// Localized short description shown under the name.
    package var displayDescription: String {
        switch self {
        case .askBeforeChanges: return L.t(AppLocalizationKey.locAccessAskBeforeDesc)
        case .editAutomatically: return L.t(AppLocalizationKey.locAccessEditAutoDesc)
        case .fullAccess: return L.t(AppLocalizationKey.locAccessFullDesc)
        }
    }

    // Legacy descriptions (kept for migration / non-localized contexts)
    package var description: String {
        switch self {
        case .askBeforeChanges: return "Ask before file changes."
        case .editAutomatically: return "Edit project files automatically; ask before leaving the project folder."
        case .fullAccess: return "Run with fewer confirmations."
        }
    }
    
    package var icon: String {
        switch self {
        case .askBeforeChanges: return "hand.raised"
        case .editAutomatically: return "pencil"
        case .fullAccess: return "bolt.fill"
        }
    }
}

package enum AgentMode: String, CaseIterable, Identifiable, Sendable {
    case build = "Build"
    case plan = "Plan"
    case compose = "Compose"

    package var displayName: String {
        switch self {
        case .build: return L.t(AppLocalizationKey.locModeBuild)
        case .plan: return L.t(AppLocalizationKey.locModePlan)
        case .compose: return L.t(AppLocalizationKey.locModeCompose)
        }
    }
    
    package var id: String { rawValue }
    
    package var icon: String {
        switch self {
        case .build: return "hammer.fill"
        case .plan: return "text.book.closed"
        case .compose: return "square.and.pencil"
        }
    }
}
