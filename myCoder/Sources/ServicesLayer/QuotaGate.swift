import Foundation

import MyCoderCore
import MyCoderStorage
/// Process-wide, cross-chat quota gate (directive 2026-11-13).
///
/// Every outgoing HTTP model request passes through `acquire` before it is
/// sent and through `recordUsage` after it returns. The gate keeps one
/// 60-second usage window per scope — provider, model and API key — so limits
/// configured for a provider apply across ALL chats, all keys and all models
/// of that provider; per-model limits apply to one model; per-key limits apply
/// to one pool member.
///
/// Defaults are unlimited (0). When a request would exceed a configured limit
/// the gate answers with the seconds until the window resets; the caller waits
/// (surfacing `QuotaWaitMessage` in the chat) and retries.
///
/// Input: provider id, model id, API key pool, limits, token estimate.
/// Output: a `QuotaDecision` — the key to use (pool-aware) or a wait verdict.
/// Dependencies: `QuotaGateLogic` (pure math), `QuotaPolicyResolver`.
package actor QuotaGate {

    /// Один гейт на `AppEnvironment` (книга, п. 3.4): лимиты общие для всех
    /// чатов приложения, но тест или второй движок создают свой гейт.
    package init() {}

    /// All configured limits for one request, resolved from app settings.
    package struct Limits {
        package var provider: QuotaGateLogic.Policy = .unlimited
        package var model: QuotaGateLogic.Policy = .unlimited
        package var perKey: QuotaGateLogic.Policy = .unlimited

        package init(provider: QuotaGateLogic.Policy = .unlimited, model: QuotaGateLogic.Policy = .unlimited, perKey: QuotaGateLogic.Policy = .unlimited) {
            self.provider = provider
            self.model = model
            self.perKey = perKey
        }

    }

    package struct QuotaDecision: Equatable {
        /// The API key to use for this request (nil = no key).
        package let apiKey: String?
        /// 0 = send now; >0 = seconds to wait before retrying.
        package let waitSeconds: Int
        /// Message for the chat while waiting (empty when waitSeconds == 0).
        package let waitMessage: String

        package init(apiKey: String? = nil, waitSeconds: Int, waitMessage: String) {
            self.apiKey = apiKey
            self.waitSeconds = waitSeconds
            self.waitMessage = waitMessage
        }

    }

    package enum Error: Swift.Error, Equatable {
        /// All keys are exhausted and the wait exceeds the caller's patience.
        case blocked(message: String)
    }

    private var providerWindows: [String: QuotaGateLogic.Window] = [:]
    private var modelWindows: [String: QuotaGateLogic.Window] = [:]
    private var keyWindows: [String: QuotaGateLogic.Window] = [:]
    /// Оценки, зарезервированные последним acquire по скоупам (F-LLM-8):
    /// recordUsage заменяет их фактическим расходом, а не прибавляет.
    private var providerEstimates: [String: Int] = [:]
    private var modelEstimates: [String: Int] = [:]
    private var keyEstimates: [String: Int] = [:]
    /// Last decision per provider (for the settings UI's online accounting).
    private var lastKeys: [String: String] = [:]

    /// Resolve the API key and the wait verdict for one request.
    ///
    /// Input: provider/model ids, pool (extra keys; the primary key heads the
    /// candidate list), limits, token estimate, now (injectable for tests).
    /// Output: `QuotaDecision` — never mutates state (pure decision).
    /// Dependencies: `QuotaGateLogic`, `Policy`.
    /// - Input: `providerID` — String, `model` — String, `primaryKey` — String?, `pool` — [String], `limits` — Limits, `tokenEstimate` — Int, `now` — Date
    /// - Output: QuotaDecision
    /// - What: Resolve the API key and the wait verdict for one request.
    /// - Dependencies: `Limits`, `QuotaDecision`
    package func decide(providerID: String,
                model: String,
                primaryKey: String?,
                pool: [String],
                limits: Limits,
                tokenEstimate: Int,
                now: Date = Date()) -> QuotaDecision {
        var candidates: [String?] = [primaryKey]
        if !pool.isEmpty {
            candidates = pool.map { $0 as String? }
            if let primary = primaryKey, !primary.isEmpty, !pool.contains(primary) {
                candidates.insert(primary, at: 0)
            }
        }

        let providerWindow = window(for: providerID, in: providerWindows, now: now)
        let modelWindow = window(for: model, in: modelWindows, now: now)

        var bestWait = 0
        var bestMessage = ""
        var bestKey: String? = primaryKey

        for candidate in candidates {
            let key = candidate ?? ""
            let keyWindow = window(for: key, in: keyWindows, now: now)
            let wait = maxWait(
                providerPolicy: limits.provider, providerWindow: providerWindow,
                modelPolicy: limits.model, modelWindow: modelWindow,
                keyPolicy: limits.perKey, keyWindow: keyWindow,
                now: now, tokenEstimate: tokenEstimate
            )
            if wait == 0 {
                return QuotaDecision(apiKey: candidate, waitSeconds: 0, waitMessage: "")
            }
            if bestWait == 0 || wait < bestWait {
                bestWait = wait
                bestKey = candidate
                bestMessage = message(for: limits, providerWindow: providerWindow,
                                     modelWindow: modelWindow, keyWindow: keyWindow,
                                     now: now, tokenEstimate: tokenEstimate)
            }
        }
        return QuotaDecision(apiKey: bestKey, waitSeconds: bestWait, waitMessage: bestMessage)
    }

    /// Reserve quota for one request. Throws `Error.blocked` when even after
    /// `maxWaitSeconds` the limits would still block (callers usually wait and
    /// retry, so this is the honest fail path).
    ///
    /// Input: provider/model ids, chosen API key, limits, token estimate, now.
    /// Output: void; records usage in every applicable window on success.
    /// Dependencies: `QuotaGateLogic`.
    /// - Input: `providerID` — String, `model` — String, `apiKey` — String?, `limits` — Limits, `tokenEstimate` — Int, `now` — Date
    /// - Output: нет
    /// - What: Reserve quota for one request. Throws `Error.blocked` when even after `maxWaitSeconds` the limits would still block (callers usually wait and retry, so this is the honest fail path).
    /// - Dependencies: `Limits`, `QuotaGateLogic.acquiring`
    package func acquire(providerID: String,
                 model: String,
                 apiKey: String?,
                 limits: Limits,
                 tokenEstimate: Int,
                 now: Date = Date()) throws {
        let decision = decide(providerID: providerID, model: model,
                              primaryKey: apiKey, pool: [],
                              limits: limits, tokenEstimate: tokenEstimate,
                              now: now)
        guard decision.waitSeconds == 0 else {
            throw Error.blocked(message: decision.waitMessage)
        }
        let key = apiKey ?? ""
        providerWindows[providerID] = QuotaGateLogic.acquiring(
            window(for: providerID, in: providerWindows, now: now),
            tokenEstimate: tokenEstimate
        )
        providerEstimates[providerID] = tokenEstimate
        modelWindows[model] = QuotaGateLogic.acquiring(
            window(for: model, in: modelWindows, now: now),
            tokenEstimate: tokenEstimate
        )
        modelEstimates[model] = tokenEstimate
        if !key.isEmpty {
            keyWindows[key] = QuotaGateLogic.acquiring(
                window(for: key, in: keyWindows, now: now),
                tokenEstimate: tokenEstimate
            )
            keyEstimates[key] = tokenEstimate
        }
        lastKeys[providerID] = key
    }

    /// Report real token usage after a response (the pre-flight estimate is
    /// replaced by the actual prompt+completion tokens).
    /// - Input: `providerID` — String, `model` — String, `apiKey` — String?, `tokens` — Int, `now` — Date
    /// - Output: нет
    /// - What: Report real token usage after a response (the pre-flight estimate is replaced by the actual prompt+completion tokens).
    /// - Dependencies: `QuotaGateLogic.isCurrent`, `QuotaGateLogic.recording`
    package func recordUsage(providerID: String, model: String, apiKey: String?,
                     tokens: Int, now: Date = Date()) {
        // F-LLM-8: заменяем зарезервированную оценку фактом; без сохранённой
        // оценки (record без acquire) — нейтральный estimated=tokens, чтобы
        // сиротская запись не раздувала окно.
        if let current = providerWindows[providerID], QuotaGateLogic.isCurrent(current, now: now) {
            let estimated = providerEstimates.removeValue(forKey: providerID) ?? tokens
            providerWindows[providerID] = QuotaGateLogic.recording(current, tokens: tokens, estimated: estimated)
        }
        if let current = modelWindows[model], QuotaGateLogic.isCurrent(current, now: now) {
            let estimated = modelEstimates.removeValue(forKey: model) ?? tokens
            modelWindows[model] = QuotaGateLogic.recording(current, tokens: tokens, estimated: estimated)
        }
        if let key = apiKey, !key.isEmpty,
           let current = keyWindows[key], QuotaGateLogic.isCurrent(current, now: now) {
            let estimated = keyEstimates.removeValue(forKey: key) ?? tokens
            keyWindows[key] = QuotaGateLogic.recording(current, tokens: tokens, estimated: estimated)
        }
    }

    /// Live snapshot for the settings UI (online accounting).
    /// - Input: `gate` — QuotaGate
    /// - Output: [QuotaScopeStatus]
    /// - What: Live snapshot for the settings UI (online accounting).
    /// - Dependencies: `QuotaGate`, `QuotaScopeStatus`
    package static func snapshot(gate: QuotaGate) async -> [QuotaScopeStatus] {
        await gate.snapshot()
    }

    /// - Input: нет.
    /// - Output: статусы по провайдерам, моделям и ключам.
    /// - What: собирает окна и остатки лимитов на текущий момент.
    /// - Dependencies: `providerWindows`, `status`.
    package func snapshot() -> [QuotaScopeStatus] {
        let now = Date()
        var result: [QuotaScopeStatus] = []
        for (id, window) in providerWindows {
            result.append(status(kind: .provider, scopeKey: id, window: window, now: now))
        }
        for (id, window) in modelWindows {
            result.append(status(kind: .model, scopeKey: id, window: window, now: now))
        }
        for (id, window) in keyWindows {
            result.append(status(kind: .apiKey, scopeKey: id, window: window, now: now))
        }
        return result
    }

    /// Only the provider-owned local accounting window; it says nothing about
    /// a remote quota, a global model window, or credentials.
    package struct ProviderQuotaWindow: Equatable, Sendable {
        package let providerID: String
        package let expiresAt: Date
    }

    /// - Input: exact provider id and the presentation sample time.
    /// - Output: the current local provider window, or nil if not observed.
    /// - What: reads only that provider's window; does not reserve or reset quota.
    /// - Dependencies: `QuotaGateLogic.isCurrent`, `QuotaGateLogic.windowSeconds`.
    package func providerQuotaWindow(for providerID: String, now: Date = Date()) -> ProviderQuotaWindow? {
        guard !providerID.isEmpty,
              let window = providerWindows[providerID],
              QuotaGateLogic.isCurrent(window, now: now) else { return nil }
        let expiration = Date(timeIntervalSince1970: window.start + QuotaGateLogic.windowSeconds)
        return ProviderQuotaWindow(providerID: providerID, expiresAt: expiration)
    }

    /// - Input: id провайдера.
    /// - Output: последний использованный ключ или nil.
    /// - What: читает `lastKeys`.
    /// - Dependencies: `lastKeys`.
    package func activeKey(for providerID: String) -> String? {
        lastKeys[providerID]
    }

    // MARK: - Private

    /// - Input: ключ, хранилище окон, время.
    /// - Output: текущее или новое окно.
    /// - What: сбрасывает устаревшее окно на текущее.
    /// - Dependencies: `QuotaGateLogic.isCurrent`, `currentWindow`.
    private func window(for key: String, in store: [String: QuotaGateLogic.Window],
                        now: Date) -> QuotaGateLogic.Window {
        guard let current = store[key], QuotaGateLogic.isCurrent(current, now: now) else {
            return QuotaGateLogic.currentWindow(now: now)
        }
        return current
    }

    /// - Input: политики и окна провайдера/модели/ключа, время, оценка токенов.
    /// - Output: максимальное ожидание сброса в секундах.
    /// - What: считает необходимое ожидание по каждому уровню и берёт максимум.
    /// - Dependencies: `QuotaGateLogic`.
    private func maxWait(providerPolicy: QuotaGateLogic.Policy,
                         providerWindow: QuotaGateLogic.Window,
                         modelPolicy: QuotaGateLogic.Policy,
                         modelWindow: QuotaGateLogic.Window,
                         keyPolicy: QuotaGateLogic.Policy,
                         keyWindow: QuotaGateLogic.Window,
                         now: Date,
                         tokenEstimate: Int) -> Int {
        var seconds = 0
        if providerPolicy.hasAnyLimit,
           !QuotaGateLogic.allows(policy: providerPolicy, window: providerWindow,
                                  tokenEstimate: tokenEstimate) {
            seconds = max(seconds, QuotaGateLogic.waitSeconds(policy: providerPolicy, window: providerWindow, now: now, tokenEstimate: tokenEstimate))
        }
        if modelPolicy.hasAnyLimit,
           !QuotaGateLogic.allows(policy: modelPolicy, window: modelWindow,
                                  tokenEstimate: tokenEstimate) {
            seconds = max(seconds, QuotaGateLogic.waitSeconds(policy: modelPolicy, window: modelWindow, now: now, tokenEstimate: tokenEstimate))
        }
        if keyPolicy.hasAnyLimit,
           !QuotaGateLogic.allows(policy: keyPolicy, window: keyWindow,
                                  tokenEstimate: tokenEstimate) {
            seconds = max(seconds, QuotaGateLogic.waitSeconds(policy: keyPolicy, window: keyWindow, now: now, tokenEstimate: tokenEstimate))
        }
        return seconds
    }

    /// - Input: лимиты, окна, время, оценка токенов.
    /// - Output: текст сообщения об ожидании.
    /// - What: выбирает причину (ключи/лимит запросов/квота токенов) и форматирует её.
    /// - Dependencies: `QuotaGateLogic.requestLimit`, `tokenQuota`, `allKeysExhausted`.
    private func message(for limits: Limits,
                         providerWindow: QuotaGateLogic.Window,
                         modelWindow: QuotaGateLogic.Window,
                         keyWindow: QuotaGateLogic.Window,
                         now: Date,
                         tokenEstimate: Int) -> String {
        if limits.provider.requestLimit > 0,
           !QuotaGateLogic.allows(policy: limits.provider, window: providerWindow,
                                  tokenEstimate: tokenEstimate) {
            return QuotaWaitMessage.requestLimit(
                limit: limits.provider.requestLimit,
                waitSeconds: QuotaGateLogic.waitSeconds(policy: limits.provider, window: providerWindow, now: now, tokenEstimate: tokenEstimate)
            )
        }
        if limits.provider.tokenQuota > 0,
           !QuotaGateLogic.allows(policy: limits.provider, window: providerWindow,
                                  tokenEstimate: tokenEstimate) {
            return QuotaWaitMessage.tokenQuota(
                quota: limits.provider.tokenQuota,
                waitSeconds: QuotaGateLogic.waitSeconds(policy: limits.provider, window: providerWindow, now: now, tokenEstimate: tokenEstimate)
            )
        }
        if limits.model.requestLimit > 0,
           !QuotaGateLogic.allows(policy: limits.model, window: modelWindow,
                                  tokenEstimate: tokenEstimate) {
            return QuotaWaitMessage.requestLimit(
                limit: limits.model.requestLimit,
                waitSeconds: QuotaGateLogic.waitSeconds(policy: limits.model, window: modelWindow, now: now, tokenEstimate: tokenEstimate)
            )
        }
        if limits.model.tokenQuota > 0,
           !QuotaGateLogic.allows(policy: limits.model, window: modelWindow,
                                  tokenEstimate: tokenEstimate) {
            return QuotaWaitMessage.tokenQuota(
                quota: limits.model.tokenQuota,
                waitSeconds: QuotaGateLogic.waitSeconds(policy: limits.model, window: modelWindow, now: now, tokenEstimate: tokenEstimate)
            )
        }
        if limits.perKey.requestLimit > 0 {
            return QuotaWaitMessage.allKeysExhausted(waitSeconds: 60)
        }
        return "Rate limit reached — waiting"
    }

    /// - Input: вид, ключ, окно, время.
    /// - Output: статус с остатком секунд до сброса.
    /// - What: считает reset и заполняет поля статуса.
    /// - Dependencies: `QuotaGateLogic.windowSeconds`, `QuotaScopeStatus`.
    private func status(kind: QuotaScopeKind,
                        scopeKey: String,
                        window: QuotaGateLogic.Window,
                        now: Date) -> QuotaScopeStatus {
        let reset = max(0, Int(ceil(window.start + QuotaGateLogic.windowSeconds - now.timeIntervalSince1970)))
        return QuotaScopeStatus(
            scopeKey: scopeKey,
            kind: kind,
            resetSeconds: reset,
            remainingRequests: nil,
            remainingTokens: nil
        )
    }
}

/// Shared pre-flight for any HTTP path (streaming and one-shot): resolves the
/// provider limits + API-key pool, decides the key, waits when a limit is hit
/// (calling `onWait` with the chat message), then reserves quota.
///
/// Input: gate, provider id, model, primary key, pool, limits, context bytes,
/// parameters (for max output tokens), max wait seconds, `onWait` callback.
/// Output: the API key to use (pool-aware) — nil when no gate/limits apply.
/// Dependencies: `QuotaGate`, `QuotaGateLogic`.
package enum QuotaPreflight {
    /// One deterministic step: decide the pool key and reserve quota when the
    /// request is allowed right now; otherwise return the wait in seconds and
    /// its chat message without sleeping (pure decision, test-friendly).
    /// - Input: `gate` — QuotaGate, `providerID` — String, `model` — String, `primaryKey` — String?, `pool` — [String], `limits` — QuotaGate.Limits, `tokenEstimate` — Int, `now` — Date
    /// - Output: (apiKey: String?, waitSeconds: Int, message: String)
    /// - What: One deterministic step: decide the pool key and reserve quota when the request is allowed right now; otherwise return the wait in seconds and its chat message without sleeping (pure decision, test-friendly).
    /// - Dependencies: `QuotaGate`, `Limits`
    package static func attempt(gate: QuotaGate,
                        providerID: String,
                        model: String,
                        primaryKey: String?,
                        pool: [String],
                        limits: QuotaGate.Limits,
                        tokenEstimate: Int,
                        now: Date = Date()) async -> (apiKey: String?, waitSeconds: Int, message: String) {
        let decision = await gate.decide(
            providerID: providerID,
            model: model,
            primaryKey: primaryKey,
            pool: pool,
            limits: limits,
            tokenEstimate: tokenEstimate,
            now: now
        )
        guard decision.waitSeconds == 0 else {
            return (nil, decision.waitSeconds, decision.waitMessage)
        }
        try? await gate.acquire(
            providerID: providerID,
            model: model,
            apiKey: decision.apiKey,
            limits: limits,
            tokenEstimate: tokenEstimate,
            now: now
        )
        return (decision.apiKey ?? primaryKey, 0, "")
    }

    /// Full pre-flight for any HTTP path (streaming and one-shot): resolves the
    /// provider limits + API-key pool, decides the key, waits when a limit is
    /// hit (calling `onWait` with the chat message), then reserves quota.
    ///
    /// Input: gate, provider id, model, primary key, pool, limits, context
    /// bytes, parameters (for max output tokens), max wait seconds, `onWait`.
    /// Output: the API key to use (pool-aware) — nil when no gate/limits apply.
    /// Dependencies: `QuotaGate`, `QuotaGateLogic`, `attempt`.
    /// - Input: `gate` — QuotaGate?, `providerID` — String, `model` — String, `primaryKey` — String?, `pool` — [String], `limits` — QuotaGate.Limits, `contextBytes` — Int, `parameters` — ModelCallParameters, `maxWaitSeconds` — Int, `onWait` — ((String) -> Void)?, `onKeyNotice` — ((String) -> Void)?
    /// - Output: String?
    /// - What: Full pre-flight for any HTTP path (streaming and one-shot): resolves the provider limits + API-key pool, decides the key, waits when a limit is hit (calling `onWait` with the chat message), then reserves quota.
    /// - Dependencies: `QuotaGate`, `Limits`, `ModelCallParameters`, `ProviderKeyHealthStore.eligible`, `API`, `QuotaGateLogic.estimatedTokens`
    package static func run(gate: QuotaGate?,
                    providerID: String,
                    model: String,
                    primaryKey: String?,
                    pool: [String],
                    limits: QuotaGate.Limits,
                    contextBytes: Int,
                    parameters: ModelCallParameters,
                    maxWaitSeconds: Int,
                    defaults: UserDefaults = .standard,
                    onWait: ((String) -> Void)?,
                    onKeyNotice: ((String) -> Void)? = nil) async throws -> String? {
        guard let gate, limits.provider.hasAnyLimit
            || limits.model.hasAnyLimit
            || limits.perKey.hasAnyLimit
            || !pool.isEmpty else {
            return primaryKey
        }
        // Ключи, отклонённые провайдером (401/403), 5 минут не используются,
        // но не выбрасываются навсегда: баланс могут пополнить (п. 1.2).
        let health = ProviderKeyHealthStore.eligible(
            providerID: providerID, primary: primaryKey, pool: pool, defaults: defaults)
        if health.deferred > 0 {
            onKeyNotice?(L.t("%@ API key(s) resting after rejection; using the next key",
                             String(health.deferred)))
        }
        let tokenEstimate = QuotaGateLogic.estimatedTokens(
            contextBytes: contextBytes,
            maxOutputTokens: parameters.maxTokens
        )
        let effectiveKey = health.primary
        var waited = 0
        while true {
            let step = await attempt(
                gate: gate,
                providerID: providerID,
                model: model,
                primaryKey: health.primary,
                pool: health.pool,
                limits: limits,
                tokenEstimate: tokenEstimate
            )
            if step.waitSeconds == 0 {
                return step.apiKey ?? effectiveKey
            }
            waited += step.waitSeconds
            if waited > maxWaitSeconds {
                throw DirectChatError.quotaBlocked(step.message)
            }
            onWait?(step.message)
            try await Task.sleep(nanoseconds: UInt64(step.waitSeconds) * 1_000_000_000)
        }
    }
}

/// Resolves the effective quota limits for one outgoing request from the
/// configured providers and per-model parameters.
///
/// Input: base URL the request goes to, model id, the custom provider catalog
/// and the per-model parameter store.
/// Output: `QuotaGate.Limits` (all zero → unlimited) plus the provider's API
/// key pool and primary key.
/// Dependencies: `CustomProvider`, `ModelCallParametersStore`,
/// `ProviderAPIKeyPoolStore`.
package enum QuotaPolicyResolver {
    package struct Resolution {
        package let limits: QuotaGate.Limits
        package let primaryKey: String?
        package let pool: [String]
        package let providerID: String?
        package let unavailable: Bool

        package init(limits: QuotaGate.Limits, primaryKey: String? = nil, pool: [String],
                     providerID: String? = nil, unavailable: Bool = false) {
            self.limits = limits
            self.primaryKey = primaryKey
            self.pool = pool
            self.providerID = providerID
            self.unavailable = unavailable
        }

    }

    /// - Input: endpoint, explicit identity/key if supplied, model and saved provider catalog.
    /// - Output: one matching provider's quota/key policy, or an unbound request policy.
    /// - What: keys and pools are only inherited from a unique, enabled direct API account.
    /// - Dependencies: CustomProvider, ProviderAPIKeyPoolStore, RetiredProviderSelection.
    package static func resolve(baseURL: String,
                        model: String,
                        providerID: String? = nil,
                        callerKey: String? = nil,
                        providers: [CustomProvider],
                        modelParams: [String: ModelCallParameters]? = nil,
                        defaults: UserDefaults = .standard) -> Resolution {
        var limits = QuotaGate.Limits()
        let unbound = Resolution(limits: limits, primaryKey: callerKey, pool: [])
        let identity = providerID.flatMap { $0.isEmpty ? nil : $0 }
        if let identity {
            if RetiredProviderSelection.matches(identity, custom: providers, local: LocalProviderLogic.load(defaults: defaults))
                || providers.contains(where: { $0.id == identity && !$0.isEnabled }) {
                return Resolution(limits: limits, pool: [], unavailable: true)
            }
        }

        let archivedIDs = Set(providers.filter { !$0.type.supportsDirectAPI }.map(\.id))
        let requestedBase = normalized(baseURL)
        let matches = providers.filter { provider in
            provider.isEnabled && provider.type.supportsDirectAPI
                && !(provider.type == .acp && provider.acpEnabled)
                && !archivedIDs.contains(provider.id)
                && (identity == nil || provider.id == identity)
                && !requestedBase.isEmpty && normalized(provider.baseURL) == requestedBase
        }
        guard matches.count == 1, let provider = matches.first,
              providers.filter({ $0.id == provider.id }).count == 1 else { return unbound }

        // Read only the matched account's key, using the same UserDefaults domain
        // as its catalog/pool. Old rows may still hold a plain legacy key.
        let stored = defaults.string(forKey: "api_key_\(provider.id)") ?? provider.apiKey
        let savedKey = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        // An explicit override (including "") stays bound to the caller, never
        // to the catalog's saved key, quota identity or rotation pool.
        if let callerKey, callerKey != savedKey || callerKey.isEmpty { return unbound }

        limits.provider = QuotaGateLogic.Policy(
            requestLimit: max(0, provider.requestLimitPerMinute),
            tokenQuota: max(0, provider.tokenQuotaPerMinute)
        )
        limits.perKey = QuotaGateLogic.Policy(requestLimit: max(0, provider.apiKeyLimitPerMinute), tokenQuota: 0)
        if let params = (modelParams ?? ModelCallParametersStore.loadAll(defaults: defaults))[model] {
            if let requestLimit = params.requestLimitPerMinute {
                limits.model.requestLimit = max(0, requestLimit)
            }
            if let tokenQuota = params.tokenQuotaPerMinute {
                limits.model.tokenQuota = max(0, tokenQuota)
            }
        }
        let primaryKey = callerKey ?? (savedKey.isEmpty ? nil : savedKey)
        SecretRedactor.register(primaryKey)
        return Resolution(limits: limits, primaryKey: primaryKey,
                          pool: ProviderAPIKeyPoolStore.load(providerID: provider.id, defaults: defaults),
                          providerID: provider.id)
    }

    /// - Input: API base URL as passed by the caller or saved in the account.
    /// - Output: whitespace- and trailing slash-trimmed URL (path case retained).
    /// - What: normalizes equivalent catalog spellings without changing origin or path.
    /// - Dependencies: Foundation CharacterSet.
    private static func normalized(_ baseURL: String) -> String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
