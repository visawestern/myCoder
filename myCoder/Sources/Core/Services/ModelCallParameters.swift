import Foundation

/// Per-model call parameters editable from the model menu popover
/// (plan Раздел 13 п.14). Persisted per model id so each model remembers its
/// own settings. Values are optional so "unset" means "use provider default".
package struct ModelCallParameters: Codable, Equatable, Hashable, Sendable {
    package var temperature: Double?
    package var maxTokens: Int?
    package var topP: Double?
    package var systemPrompt: String?
    /// Per-model request limit (requests per 60 s window). nil = inherit
    /// provider setting / no limit. Enforced by `QuotaGate`.
    package var requestLimitPerMinute: Int?
    /// Per-model token quota per 60 s window. nil = inherit / no quota.
    package var tokenQuotaPerMinute: Int?

    package init(temperature: Double? = nil, maxTokens: Int? = nil, topP: Double? = nil,
         systemPrompt: String? = nil,
         requestLimitPerMinute: Int? = nil,
         tokenQuotaPerMinute: Int? = nil) {
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.topP = topP
        self.systemPrompt = systemPrompt
        self.requestLimitPerMinute = requestLimitPerMinute
        self.tokenQuotaPerMinute = tokenQuotaPerMinute
    }

    /// The saved values shown by the settings editor. Keep numeric text
    /// parseable by Double/Int and leave unset values blank for provider defaults.
    package var editorFields: (temperature: String, maxTokens: String, topP: String, systemPrompt: String) {
        (
            temperature.map { String($0) } ?? "",
            maxTokens.map { String($0) } ?? "",
            topP.map { String($0) } ?? "",
            systemPrompt ?? ""
        )
    }

    /// Whether any parameter is customized (for a badge/indicator).
    package var isCustomized: Bool {
        temperature != nil
            || maxTokens != nil
            || topP != nil
            || !(systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || requestLimitPerMinute != nil
            || tokenQuotaPerMinute != nil
    }
}

/// Runtime parameter surface discovered from a vendor's live model UI.
/// `values` is a safe snapshot; user overrides remain in ModelCallParametersStore.
package struct WebModelParameterProfile: Codable, Equatable, Hashable {
    package var availableKeys: [String]
    package var labels: [String]
    package var values: ModelCallParameters

    package init(availableKeys: [String] = [], labels: [String] = [], values: ModelCallParameters = ModelCallParameters()) {
        self.availableKeys = availableKeys
        self.labels = labels
        self.values = values
    }

    package var isEmpty: Bool { availableKeys.isEmpty && labels.isEmpty && !values.isCustomized }
}

/// Pure persistence + serialization of per-model parameters (plan Раздел 13 п.14).
package enum ModelCallParametersStore {
    package static let storageKey = "com.mycoder.modelCallParameters"

    /// - Input: `defaults`.
    /// - Output: карта modelID → параметры.
    /// - What: декодирует JSON по storageKey.
    /// - Dependencies: `storageKey`, `JSONDecoder`.
    package static func loadAll(defaults: UserDefaults = .standard) -> [String: ModelCallParameters] {
        loadAll(storage: .userDefaults(defaults))
    }

    /// - Input: карта и defaults.
    /// - Output: нет.
    /// - What: кодирует JSON и пишет по storageKey.
    /// - Dependencies: `storageKey`, `JSONEncoder`.
    package static func saveAll(_ map: [String: ModelCallParameters], defaults: UserDefaults = .standard) {
        saveAll(map, storage: .userDefaults(defaults))
    }

    /// - Input: id модели и defaults.
    /// - Output: нормализованные параметры модели (или пустые).
    /// - What: достаёт из карты и нормализует.
    /// - Dependencies: `loadAll`, `normalized`.
    package static func parameters(for modelID: String, defaults: UserDefaults = .standard) -> ModelCallParameters {
        parameters(for: modelID, storage: .userDefaults(defaults))
    }

    /// - Input: параметры, id модели, defaults.
    /// - Output: нет.
    /// - What: нормализует и сохраняет кастомизированные параметры, иначе удаляет.
    /// - Dependencies: `loadAll`, `saveAll`, `normalized`.
    package static func set(_ params: ModelCallParameters, for modelID: String, defaults: UserDefaults = .standard) {
        set(params, for: modelID, storage: .userDefaults(defaults))
    }

    /// - Input: explicit raw model parameter owner.
    /// - Output: decoded parameter map or empty map.
    /// - What: decode the same exact JSON key without fallback.
    /// - Dependencies: JSONDecoder and ModelCallParameters.
    package static func loadAll(storage: RawSettingsDataAccess) -> [String: ModelCallParameters] {
        guard let data = storage.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: ModelCallParameters].self, from: data) else { // best-effort: missing or malformed map reads empty; no write is performed by load.
            return [:]
        }
        return map
    }

    /// - Input: parameter map and owner.
    /// - Output: none.
    /// - What: write same JSON encoding to exact existing key.
    /// - Dependencies: JSONEncoder and RawSettingsDataAccess.
    package static func saveAll(_ map: [String: ModelCallParameters], storage: RawSettingsDataAccess) {
        if let data = try? JSONEncoder().encode(map) { // best-effort: encoding failure preserves the prior saved parameter map.
            storage.set(data, forKey: storageKey)
        }
    }

    /// - Input: model ID and owner.
    /// - Output: normalized stored model parameters.
    /// - What: read only the existing model entry or defaults.
    /// - Dependencies: loadAll and normalized.
    package static func parameters(for modelID: String, storage: RawSettingsDataAccess) -> ModelCallParameters {
        normalized(loadAll(storage: storage)[modelID] ?? ModelCallParameters())
    }

    /// - Input: model parameters, ID and owner.
    /// - Output: none.
    /// - What: preserve trimming and empty-entry removal before storing.
    /// - Dependencies: loadAll, normalized and saveAll.
    package static func set(_ params: ModelCallParameters, for modelID: String, storage: RawSettingsDataAccess) {
        var map = loadAll(storage: storage)
        let value = normalized(params)
        if value.isCustomized {
            map[modelID] = value
        } else {
            map.removeValue(forKey: modelID)
        }
        saveAll(map, storage: storage)
    }

    /// Build the request body fragment for a provider call (only set keys).
    /// - Input: `params` — ModelCallParameters
    /// - Output: поля JSON для тела запроса.
    /// - What: Build the request body fragment for a provider call (only set keys).
    /// - Dependencies: `ModelCallParameters`, `JSONValue`
    package static func requestFragment(_ params: ModelCallParameters) -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        if let t = params.temperature { body["temperature"] = .number(t) }
        if let m = params.maxTokens { body["max_tokens"] = .number(Double(m)) }
        if let p = params.topP { body["top_p"] = .number(p) }
        if let s = params.systemPrompt {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { body["system"] = .string(trimmed) }
        }
        return body
    }

    /// - Input: параметры.
    /// - Output: параметры с обрезанными строками.
    /// - What: тримит опциональные строки и обнуляет пустые.
    /// - Dependencies: `ModelCallParameters`.
    private static func normalized(_ params: ModelCallParameters) -> ModelCallParameters {
        var value = params
        if let prompt = value.systemPrompt {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            value.systemPrompt = trimmed.isEmpty ? nil : trimmed
        }
        return value
    }
}
