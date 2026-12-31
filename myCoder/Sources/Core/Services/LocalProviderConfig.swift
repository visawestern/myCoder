import Foundation

/// Only STRATA is available to connect. Older local kinds are Codable for history.
package enum LocalProviderKind: String, Codable, CaseIterable, Identifiable {
    case ollama
    case openCode
    /// STRATA local inference server (OpenAI-compatible /v1 API, port 8399).
    case strata

    package var id: String { rawValue }
    /// Retired tags exist only so archives remain decodable.
    package var supportsDirectAPI: Bool { self == .strata }
    package static let selectableKinds = allCases.filter(\.supportsDirectAPI)

    package var displayName: String {
        switch self {
        case .ollama: return "Ollama"
        case .openCode: return "OpenCode"
        case .strata: return "STRATA"
        }
    }

    package var icon: String {
        switch self {
        case .ollama: return "desktopcomputer"
        case .openCode: return "terminal"
        case .strata: return "square.stack.3d.up"
        }
    }

    /// Health-check endpoint path used to verify the local HTTP server is up.
    package var healthPath: String {
        switch self {
        case .ollama: return ""
        case .openCode: return ""
        case .strata: return "/v1/models"
        }
    }

    package var defaultPort: Int {
        switch self {
        case .ollama: return 11434
        case .openCode: return 4096
        case .strata: return 8399
        }
    }
}

/// A typed record preserves prior settings; active local APIs use explicit HTTP addresses.
package struct LocalProviderConfig: Identifiable, Codable, Equatable {
    package let id: String
    package var kind: LocalProviderKind
    /// Optional user-visible name. Empty/nil falls back to the kind name.
    package var name: String?
    package var host: String
    package var port: Int
    package var isEnabled: Bool
    package var models: [String]
    /// Basic-auth username for the local HTTP API, when configured.
    /// Empty = no auth header is sent.
    package var username: String
    /// Historical vendor field; never used to route a new request.
    package var openCodeProviderID: String

    package enum CodingKeys: String, CodingKey {
        case id, kind, name, host, port, isEnabled, models, username, openCodeProviderID
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(LocalProviderKind.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        models = try c.decode([String].self, forKey: .models)
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        openCodeProviderID = try c.decodeIfPresent(String.self, forKey: .openCodeProviderID) ?? "opencode"
    }

    package init(id: String = UUID().uuidString,
         kind: LocalProviderKind,
         name: String? = nil,
         host: String = "127.0.0.1",
         port: Int? = nil,
         isEnabled: Bool = true,
         models: [String] = [],
         username: String = "",
         openCodeProviderID: String = "opencode") {
        self.id = id
        self.kind = kind
        self.name = name
        self.host = host
        self.port = port ?? kind.defaultPort
        self.isEnabled = isEnabled
        self.models = models
        self.username = username
        self.openCodeProviderID = openCodeProviderID
    }

    /// Base URL for the serve endpoint (used for health-check and model list).
    package var serveBaseURL: String { "http://\(host):\(port)" }

    /// Endpoint the client actually talks to. Every supported local kind
    /// serves its API from the plain origin.
    package var apiBaseURL: String { serveBaseURL }

    package var healthURL: String { apiBaseURL + kind.healthPath }

    package var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? kind.displayName : trimmed
    }

    /// UserDefaults identifier for this provider's basic-auth password.
    package var passwordStoreIdentifier: String { "local-provider-password-\(id)" }

    /// Pure Basic-auth header value, or nil when no password is set.
    /// The password travels as a parameter (never read here) so the helper
    /// stays testable without touching the UserDefaults.
    /// - Input: `username` — String, `password` — String
    /// - Output: String?
    /// - What: Pure Basic-auth header value, or nil when no password is set. The password travels as a parameter (never read here) so the helper stays testable without touching the UserDefaults.
    /// - Dependencies: `Basic`
    package static func basicAuthHeader(username: String, password: String) -> String? {
        guard !password.isEmpty else { return nil }
        let credentials = "\(username):\(password)"
        guard let data = credentials.data(using: .utf8) else { return nil }
        return "Basic " + data.base64EncodedString()
    }

    /// HTTP headers for authenticated requests to this provider's server.
    /// Password comes from the UserDefaults; missing/empty password = no header.
    /// - Input: нет
    /// - Output: [String: String]
    /// - What: HTTP headers for authenticated requests to this provider's server. Password comes from the UserDefaults; missing/empty password = no header.
    /// - Dependencies: `ProviderAPIKeyStore()`, `Authorization`
    package func authHeaders() -> [String: String] {
        guard kind.supportsDirectAPI, !username.isEmpty,
              let password = try? ProviderAPIKeyStore().getSecret(identifier: passwordStoreIdentifier),
              let header = Self.basicAuthHeader(username: username, password: password) else {
            return [:]
        }
        return ["Authorization": header]
    }

    /// Resolve the supplied owner only; callers needing the distinction between
    /// absent credentials and a retired owner use the throwing variant.
    /// - Input: the explicitly supplied credential store.
    /// - Output: Basic-auth headers, or no headers when unavailable.
    /// - What: Provides the nonthrowing inspection view of the explicit owner only.
    /// - Dependencies: ownedAuthHeaders.
    package func authHeaders(credentialStore: ProviderAPIKeyStore) -> [String: String] {
        (try? ownedAuthHeaders(credentialStore: credentialStore)) ?? [:] // best-effort: nonthrowing inspection exposes no headers on refusal; physical callers use the throwing resolver.
    }

    /// Read no global preferences and do not silently treat unavailable ownership
    /// as a valid anonymous physical route.
    /// - Input: the explicitly supplied credential store.
    /// - Output: exact Basic-auth headers or empty for absent credentials; throws on unavailable ownership.
    /// - What: Rejects unbound or retired owners before physical dispatch.
    /// - Dependencies: ProviderAPIKeyStore, basicAuthHeader.
    package func ownedAuthHeaders(credentialStore: ProviderAPIKeyStore) throws -> [String: String] {
        guard kind.supportsDirectAPI else { return [:] }
        try credentialStore.requireExplicitBackend()
        guard !username.isEmpty,
              let password = try credentialStore.readOwnedSecret(identifier: passwordStoreIdentifier),
              let header = Self.basicAuthHeader(username: username, password: password) else { return [:] }
        return ["Authorization": header]
    }

    /// Store the basic-auth password separately from the serialized provider row.
    /// - Input: `password` — String
    /// - Output: нет
    /// - What: Store the basic-auth password separately from the serialized provider row.
    /// - Dependencies: `ProviderAPIKeyStore()`
    package func savePassword(_ password: String) throws {
        guard kind.supportsDirectAPI else { return }
        if password.isEmpty {
            try? ProviderAPIKeyStore().deleteSecret(identifier: passwordStoreIdentifier)
            return
        }
        try ProviderAPIKeyStore().saveSecret(password, identifier: passwordStoreIdentifier)
    }

    /// Save/delete only through the explicitly supplied credential owner.
    /// In this overload an unavailable owner is not mistaken for a successful delete.
    /// - Input: password and the explicitly supplied credential store.
    /// - Output: none; throws for unavailable owner or failed mutation.
    /// - What: Saves or removes only the exact local password in the supplied owner.
    /// - Dependencies: ProviderAPIKeyStore.requireExplicitBackend, saveSecret, deleteSecret.
    package func savePassword(_ password: String, credentialStore: ProviderAPIKeyStore) throws {
        guard kind.supportsDirectAPI else { return }
        try credentialStore.requireExplicitBackend()
        if password.isEmpty {
            try credentialStore.deleteSecret(identifier: passwordStoreIdentifier)
            return
        }
        try credentialStore.saveSecret(password, identifier: passwordStoreIdentifier)
    }
}

/// Pure logic for the unified Providers tab (plan Раздел 1 Блок 3-5).
package enum LocalProviderLogic {
    package static let storageKey = "com.mycoder.localProviders"

    /// Persist local providers to UserDefaults (plan Блок 4 п.38).
    /// - Input: `providers` — [LocalProviderConfig], `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Persist local providers to UserDefaults (plan Блок 4 п.38).
    /// - Dependencies: `LocalProviderConfig`, `UserDefaults`, `JSONEncoder`, `NotificationCenter.default`
    package static func save(_ providers: [LocalProviderConfig], defaults: UserDefaults = .standard) {
        if let proposed = try? JSONEncoder().encode(providers),
           let data = ArchivedProviderRows.preserving(
               previous: defaults.data(forKey: storageKey), proposed: proposed, typeKey: "kind",
               active: { LocalProviderKind(rawValue: $0)?.supportsDirectAPI == true }) {
            defaults.set(data, forKey: storageKey)
        }
        NotificationCenter.default.post(name: .providersChanged, object: nil)
    }

    /// - Input: `defaults`.
    /// - Output: сохранённые локальные провайдеры или [].
    /// - What: декодирует JSON-массив по storageKey.
    /// - Dependencies: `storageKey`, `JSONSerialization`, `LocalProviderConfig`.
    package static func load(defaults: UserDefaults = .standard) -> [LocalProviderConfig] {
        guard let data = defaults.data(forKey: storageKey),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return []
        }
        // Decode one entry at a time so a legacy provider kind that no longer
        // exists (localAgent / acp / openAICompatible) is dropped without
        // wiping every other configured local provider.
        let decoder = JSONDecoder()
        var providers: [LocalProviderConfig] = []
        for item in raw {
            guard let row = item as? [String: Any],
                  let itemData = try? JSONSerialization.data(withJSONObject: row) else { continue }
            if let provider = try? decoder.decode(LocalProviderConfig.self, from: itemData) {
                providers.append(provider)
            } else if let id = row["id"] as? String, let tag = row["kind"] as? String,
                      let kind = LocalProviderKind(rawValue: tag), !kind.supportsDirectAPI {
                // Even a damaged old row reserves its ID; do not route it to a different account.
                providers.append(LocalProviderConfig(id: id, kind: kind, name: row["name"] as? String,
                                                     host: "", port: 0, isEnabled: false))
            }
        }
        return providers
    }

    /// Persist an edited local provider (host, port, credentials, models).
    /// - Input: `config` — LocalProviderConfig, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Persist an edited local provider (host, port, credentials, models).
    /// - Dependencies: `LocalProviderConfig`, `UserDefaults`
    package static func update(_ config: LocalProviderConfig, defaults: UserDefaults = .standard) {
        guard config.kind.supportsDirectAPI else { return }
        var providers = load(defaults: defaults)
        if let index = providers.firstIndex(where: { $0.id == config.id }) {
            providers[index] = config
        } else {
            providers.append(config)
        }
        save(providers, defaults: defaults)
    }

    /// Delete a local provider and return the remaining list.
    @discardableResult
    /// - Input: `id` — String, `defaults` — UserDefaults
    /// - Output: [LocalProviderConfig]
    /// - What: Delete a local provider and return the remaining list.
    /// - Dependencies: `UserDefaults`, `LocalProviderConfig`
    package static func remove(id: String, defaults: UserDefaults = .standard) -> [LocalProviderConfig] {
        var providers = load(defaults: defaults)
        providers.removeAll { $0.id == id && $0.kind.supportsDirectAPI }
        save(providers, defaults: defaults)
        return providers
    }

    /// Disable or re-enable a local provider without deleting it.
    /// - Input: `id` — String, `isEnabled` — Bool, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Disable or re-enable a local provider without deleting it.
    /// - Dependencies: `UserDefaults`
    package static func setEnabled(id: String, isEnabled: Bool, defaults: UserDefaults = .standard) {
        var providers = load(defaults: defaults)
        guard let index = providers.firstIndex(where: { $0.id == id && $0.kind.supportsDirectAPI }) else { return }
        providers[index].isEnabled = isEnabled
        save(providers, defaults: defaults)
    }

    /// Current switch state of one local provider, read from the config so a
    /// card never shows the value it was created with.
    /// - Input: `id` — String, `defaults` — UserDefaults
    /// - Output: Bool
    /// - What: Current switch state of one local provider, read from the config so a card never shows the value it was created with.
    /// - Dependencies: `UserDefaults`
    package static func isEnabled(id: String, defaults: UserDefaults = .standard) -> Bool {
        load(defaults: defaults).first(where: { $0.id == id && $0.kind.supportsDirectAPI })?.isEnabled ?? false
    }

    /// Remove one model from a local provider's stored catalog.
    /// - Input: `modelID` — String, `providerID` — String, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Remove one model from a local provider's stored catalog.
    /// - Dependencies: `UserDefaults`
    package static func removeModel(_ modelID: String, from providerID: String, defaults: UserDefaults = .standard) {
        var providers = load(defaults: defaults)
        guard let index = providers.firstIndex(where: { $0.id == providerID && $0.kind.supportsDirectAPI }) else { return }
        providers[index].models.removeAll { $0 == modelID }
        save(providers, defaults: defaults)
    }

    /// Merge local providers into the unified provider option list alongside
    /// server + custom providers (plan Блок 4 п.39).
    /// - Input: `locals` — [LocalProviderConfig], `includeDisabled` — Bool
    /// - Output: [ProviderOption]
    /// - What: Merge local providers into the unified provider option list alongside server + custom providers (plan Блок 4 п.39).
    /// - Dependencies: `LocalProviderConfig`, `ProviderOption`
    package static func providerOptions(
        from locals: [LocalProviderConfig],
        includeDisabled: Bool = false
    ) -> [ProviderOption] {
        locals.filter { $0.kind.supportsDirectAPI && (includeDisabled || $0.isEnabled) }.map {
            ProviderOption(id: $0.id, name: $0.displayName, isCustom: true, isConnected: $0.isEnabled)
        }
    }

    /// - Input: a local provider record.
    /// - Output: actual API models or nil on an unsupported kind or failure.
    /// - What: exits before credential/transport access for historical records.
    /// - Dependencies: URLSession, ProviderAutoDetector.parseOpenAIModels.
    package static func fetchModels(for config: LocalProviderConfig) async -> [String]? {
        await fetchModels(for: config, credentialHeaders: { config.authHeaders() })
    }

    /// The same physical catalog request using only the supplied credential owner.
    /// Unavailable explicit credentials stop the request before dispatch.
    /// - Input: local provider configuration and explicit credential store.
    /// - Output: model identifiers or nil when credentials or the request are unavailable.
    /// - What: Uses the supplied owner before the supported local catalog request.
    /// - Dependencies: ownedAuthHeaders, fetchModels credentialHeaders overload.
    package static func fetchModels(for config: LocalProviderConfig,
                                   credentialStore: ProviderAPIKeyStore) async -> [String]? {
        await fetchModels(for: config, credentialHeaders: {
            try config.ownedAuthHeaders(credentialStore: credentialStore)
        })
    }

    /// One physical request implementation. Preserve supported-kind and URL
    /// validation before invoking the supplied one-time credential lookup.
    /// - Input: local provider configuration and the one-shot throwing header resolver.
    /// - Output: parsed model identifiers, or nil on a refused or failed request.
    /// - What: Validates supported kind, URL and credentials before sending the catalog request.
    /// - Dependencies: URLSession, ProviderAutoDetector.parseOpenAIModels.
    private static func fetchModels(for config: LocalProviderConfig,
                                    credentialHeaders: @Sendable () throws -> [String: String]) async -> [String]? {
        guard config.kind.supportsDirectAPI else { return nil }
        let endpoint = config.serveBaseURL + "/v1/models"
        guard let url = URL(string: endpoint) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let headers = try? credentialHeaders() else { return nil } // best-effort: credential failure is a refused catalog request; no request is dispatched.
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return ProviderAutoDetector.parseOpenAIModels(data)
        } catch {
            return nil
        }
    }

}

/// Confirmation step for auto-detection (E23 — Раздел 9 п.30): the detector
/// must never add a provider on its own; it presents the finding and the user
/// explicitly confirms ("Подтвердить и добавить") or cancels. This logic builds
/// the confirmation copy and the config that confirmation would add, keeping
/// the no-auto-add rule testable and out of the view.
package enum LocalProviderConfirmLogic {

    /// Short title naming the detected provider kind.
    /// - Input: `info` — DetectedProviderInfo
    /// - Output: String
    /// - What: Short title naming the detected provider kind.
    /// - Dependencies: `DetectedProviderInfo`, `Detected`
    package static func title(for info: DetectedProviderInfo) -> String {
        "Detected: \(displayName(for: info.kind))"
    }

    /// Full confirmation copy: endpoint + model count.
    /// - Input: `info` — DetectedProviderInfo, `host` — String, `port` — Int
    /// - Output: String
    /// - What: Full confirmation copy: endpoint + model count.
    /// - Dependencies: `DetectedProviderInfo`, `Found`, `Add`
    package static func message(for info: DetectedProviderInfo, host: String, port: Int) -> String {
        "Found a \(displayName(for: info.kind)) provider at \(host):\(port) with \(info.models.count) model(s). Add it?"
    }

    /// - Input: a confirmed detection and its address.
    /// - Output: an unsaved local provider record.
    /// - What: constructs the supported local API connection without changing preferences.
    /// - Dependencies: DetectedProviderInfo, LocalProviderConfig.
    package static func config(from info: DetectedProviderInfo, host: String, port: Int) -> LocalProviderConfig {
        let kind: LocalProviderKind
        switch info.kind {
        case .strata: kind = .strata
        }
        return LocalProviderConfig(kind: kind, host: host, port: port, models: info.models)
    }

    /// Pure credential attach for the confirm step: username persists on the
    /// config; the password is returned for the caller to store in the
    /// UserDefaults (never in UserDefaults — see OC-1 test).
    /// Returns the updated config (password is NOT embedded in it).
    /// - Input: `config` — LocalProviderConfig, `username` — String
    /// - Output: LocalProviderConfig
    /// - What: Pure credential attach for the confirm step: username persists on the config; the password is returned for the caller to store in the UserDefaults (never in UserDefaults — see OC-1 test). Returns the updated config (password is NOT embedded in it).
    /// - Dependencies: `LocalProviderConfig`
    package static func applyCredentials(to config: LocalProviderConfig, username: String) -> LocalProviderConfig {
        var updated = config
        updated.username = username
        return updated
    }

    /// True when a config for the same host:port is already configured —
    /// confirming a duplicate would add nothing (E23 dedupe, kept testable and
    /// out of the view).
    /// - Input: `locals` — [LocalProviderConfig], `cfg` — LocalProviderConfig
    /// - Output: Bool
    /// - What: True when a config for the same host:port is already configured — confirming a duplicate would add nothing (E23 dedupe, kept testable and out of the view).
    /// - Dependencies: `LocalProviderConfig`
    package static func isDuplicate(_ locals: [LocalProviderConfig], of cfg: LocalProviderConfig) -> Bool {
        locals.contains { $0.host == cfg.host && $0.port == cfg.port }
    }

    /// - Input: вид найденного провайдера.
    /// - Output: имя поддерживаемого обнаруженного сервиса.
    /// - What: switch по `DetectedProviderInfo.Kind`.
    /// - Dependencies: `DetectedProviderInfo`.
    package static func displayName(for kind: DetectedProviderInfo.Kind) -> String {
        switch kind {
        case .strata: return "STRATA"
        }
    }
}

/// User-facing status lines for the auto-detect flow (E23). Detection must
/// never add a provider on its own, and the status line must not claim a
/// provider was added when it was only detected, cancelled, or confirmed —
/// the old single "Detected: …" line was still shown after a cancel.
package enum AutoDetectStatusText {
    /// Heuristic warning for non-local addresses (plan Блок 3 п.34). Returns
    /// nil for local addresses so the caller can compose it ahead of the result.
    /// - Input: `host` — String
    /// - Output: String?
    /// - What: Heuristic warning for non-local addresses (plan Блок 3 п.34). Returns nil for local addresses so the caller can compose it ahead of the result.
    /// - Dependencies: `ProviderAutoDetector.isLikelyLocal`, `Warning`
    package static func warningForNonLocal(_ host: String) -> String? {
        ProviderAutoDetector.isLikelyLocal(host) ? nil : "Warning: \(host) is not a local address."
    }

    /// Shown right after detection, BEFORE the user confirms.
    /// - Input: `info` — DetectedProviderInfo, `host` — String, `port` — Int
    /// - Output: String
    /// - What: Shown right after detection, BEFORE the user confirms.
    /// - Dependencies: `DetectedProviderInfo`, `Detected`, `LocalProviderConfirmLogic.displayName`, `Confirm`
    package static func detected(_ info: DetectedProviderInfo, host: String, port: Int) -> String {
        "Detected: \(LocalProviderConfirmLogic.displayName(for: info.kind)), \(info.models.count) model(s). Confirm to add."
    }

    /// - Input: host и port.
    /// - Output: сообщение «ничего не найдено».
    /// - What: подсказывает добавить вручную.
    /// - Dependencies: нет.
    package static func nothingDetected(host: String, port: Int) -> String {
        "Nothing detected at \(host):\(port). Add manually below."
    }

    /// - Input: найденный провайдер, host, port.
    /// - Output: сообщение об успешном добавлении.
    /// - What: подставляет displayName провайдера и адрес.
    /// - Dependencies: `LocalProviderConfirmLogic.displayName`.
    package static func confirmed(_ info: DetectedProviderInfo, host: String, port: Int) -> String {
        "Added: \(LocalProviderConfirmLogic.displayName(for: info.kind)) at \(host):\(port)."
    }

    /// - Input: нет.
    /// - Output: сообщение об отмене.
    /// - What: фиксирует, что ничего не добавлено.
    /// - Dependencies: нет.
    package static func cancelled() -> String {
        "Detection cancelled — nothing was added."
    }

    /// - Input: нет.
    /// - Output: текст ошибки адреса.
    /// - What: подсказывает формат `host:port`.
    /// - Dependencies: нет.
    package static func invalidAddress() -> String {
        "Enter an address as host:port."
    }
}

/// Pure reconcile for background model-list refreshes of local providers.
/// Refresh must never leave the user model-less: a failed/empty refresh
/// keeps the current selection, and an empty selection takes the first
/// fresh model. No I/O here — fetching + persistence stay in the caller.
package enum LocalModelRefreshLogic {
    /// - Input: текущая строка и свежие варианты.
    /// - Output: согласованное значение.
    /// - What: сохраняет текущее, если оно ещё доступно, иначе первый свежий.
    /// - Dependencies: нет.
    package static func reconcile(current: String, fresh: [String]) -> String {
        if fresh.isEmpty { return current }
        if current.isEmpty { return fresh[0] }
        return fresh.contains(current) ? current : fresh[0]
    }
}
