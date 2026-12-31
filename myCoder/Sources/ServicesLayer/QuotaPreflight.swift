import Foundation

import MyCoderCore
import MyCoderStorage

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
                    roleRequestDomain: RoleRequestDomain? = nil,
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
        let health: (primary: String?, pool: [String], deferred: Int)
        if let roleRequestDomain {
            health = await roleRequestDomain.eligibleQuotaKeys(providerID: providerID, primary: primaryKey, pool: pool)
        } else {
            health = ProviderKeyHealthStore.eligible(
                providerID: providerID, primary: primaryKey, pool: pool, defaults: defaults)
        }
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
