import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure, deterministic budget math for per-minute request/token quotas
/// (directive 2026-11-13: per-model, per-provider cross-chat and per-API-key
/// limits + token quotas like Google's ~250k tokens/min; all default off).
///
/// A quota is a fixed 60-second window counted from an epoch-aligned boundary
/// (the start of the minute containing `now`): a window starts at
/// floor(now / 60) * 60 and ends 60 s later. Usage recorded in an earlier
/// window is irrelevant to the current one, so the limiter self-resets every
/// minute without any timer.
///
/// Input: a `QuotaPolicy` (limits; 0 = unlimited), the current window usage,
/// the request weight and token estimate.
/// Output: allow/deny answers, wait seconds, and the updated window after an
/// allowed acquisition.
/// Dependencies: none (Foundation Date only), fully unit-testable.
package enum QuotaGateLogic {

    /// Seconds per window. Fixed at 60 for every limit kind.
    package static let windowSeconds: TimeInterval = 60

    /// One fixed 60-second usage window.
    package struct Window: Equatable {
        /// Epoch seconds of the window's start (multiple of 60).
        package var start: Double
        package var usedRequests: Int
        package var usedTokens: Int

        package init(start: Double, usedRequests: Int, usedTokens: Int) {
            self.start = start
            self.usedRequests = usedRequests
            self.usedTokens = usedTokens
        }

    }

    /// Limits for one scope (provider / model / key). 0 means unlimited.
    package struct Policy: Equatable, Sendable {
        package var requestLimit: Int
        package var tokenQuota: Int

        package init(requestLimit: Int, tokenQuota: Int) {
            self.requestLimit = requestLimit
            self.tokenQuota = tokenQuota
        }

        package static let unlimited = Policy(requestLimit: 0, tokenQuota: 0)

        package var hasAnyLimit: Bool { requestLimit > 0 || tokenQuota > 0 }
    }

    /// The window covering `now` (epoch-aligned minute boundary).
    /// - Input: `now` — Date
    /// - Output: Window
    /// - What: The window covering `now` (epoch-aligned minute boundary).
    /// - Dependencies: `Window`
    package static func currentWindow(now: Date = Date()) -> Window {
        let epoch = now.timeIntervalSince1970
        let start = floor(epoch / windowSeconds) * windowSeconds
        return Window(start: start, usedRequests: 0, usedTokens: 0)
    }

    /// True when the window for `now` is still the one `window` belongs to
    /// (false → the window aged out and a fresh one must be used).
    /// - Input: `window` — Window, `now` — Date
    /// - Output: Bool
    /// - What: True when the window for `now` is still the one `window` belongs to (false → the window aged out and a fresh one must be used).
    /// - Dependencies: `Window`
    package static func isCurrent(_ window: Window, now: Date = Date()) -> Bool {
        window.start == currentWindow(now: now).start
    }

    /// Whether an acquisition of `requestCount` requests consuming roughly
    /// `tokenEstimate` tokens fits inside `policy` given `window` usage.
    ///
    /// Input: policy, window, request count (≥1), token estimate (≥0).
    /// Output: true when both dimensions stay under their configured limits.
    /// Dependencies: none.
    /// - Input: `policy` — Policy, `window` — Window, `requestCount` — Int, `tokenEstimate` — Int
    /// - Output: Bool
    /// - What: Whether an acquisition of `requestCount` requests consuming roughly `tokenEstimate` tokens fits inside `policy` given `window` usage.
    /// - Dependencies: `Policy`, `Window`
    package static func allows(policy: Policy,
                       window: Window,
                       requestCount: Int = 1,
                       tokenEstimate: Int = 0) -> Bool {
        if policy.requestLimit > 0, window.usedRequests + requestCount > policy.requestLimit {
            return false
        }
        if policy.tokenQuota > 0, window.usedTokens + tokenEstimate > policy.tokenQuota {
            return false
        }
        return true
    }

    /// Seconds until the blocking dimension frees up. With a 60 s fixed window
    /// the wait is always (window end − now) when a limit is already reached;
    /// returns 0 when the acquisition is allowed right now.
    ///
    /// Input: policy, window, now, request count and token estimate.
    /// Output: 0 when allowed; otherwise whole seconds to the window end.
    /// Dependencies: `allows`, `currentWindow`.
    /// - Input: `policy` — Policy, `window` — Window, `now` — Date, `requestCount` — Int, `tokenEstimate` — Int
    /// - Output: Int
    /// - What: Seconds until the blocking dimension frees up. With a 60 s fixed window the wait is always (window end − now) when a limit is already reached; returns 0 when the acquisition is allowed right now.
    /// - Dependencies: `Policy`, `Window`
    package static func waitSeconds(policy: Policy,
                            window: Window,
                            now: Date = Date(),
                            requestCount: Int = 1,
                            tokenEstimate: Int = 0) -> Int {
        guard policy.hasAnyLimit,
              !allows(policy: policy, window: window,
                      requestCount: requestCount, tokenEstimate: tokenEstimate) else {
            return 0
        }
        let end = window.start + windowSeconds
        return max(1, Int(ceil(end - now.timeIntervalSince1970)))
    }

    /// The window after an allowed acquisition (usedRequests + requestCount,
    /// usedTokens + tokenEstimate). Callers must have checked `allows` first.
    /// - Input: `window` — Window, `requestCount` — Int, `tokenEstimate` — Int
    /// - Output: Window
    /// - What: The window after an allowed acquisition (usedRequests + requestCount, usedTokens + tokenEstimate). Callers must have checked `allows` first.
    /// - Dependencies: `Window`
    package static func acquiring(_ window: Window,
                          requestCount: Int = 1,
                          tokenEstimate: Int = 0) -> Window {
        Window(start: window.start,
               usedRequests: window.usedRequests + requestCount,
               usedTokens: window.usedTokens + tokenEstimate)
    }

    /// The window after reporting real token usage from a response: the
    /// pre-flight estimate reserved by `acquiring` is REPLACED by actual
    /// tokens (used - estimated + actual, never below zero) — F-LLM-8:
    /// previously actuals ADDED on top of the estimate, counting every
    /// request roughly twice in the token window.
    /// - Input: `window` — Window, `tokens` — Int, `estimated` — Int
    /// - Output: Window
    /// - What: The window after reporting real token usage from a response: the pre-flight estimate reserved by `acquiring` is REPLACED by actual tokens (used - estimated + actual, never below zero) — F-LLM-8: previously actuals ADDED on top of the estimate, counting every request roughly twice in the token window.
    /// - Dependencies: `Window`
    package static func recording(_ window: Window, tokens: Int, estimated: Int) -> Window {
        Window(start: window.start,
               usedRequests: window.usedRequests,
               usedTokens: max(0, window.usedTokens - estimated + tokens))
    }

    /// Estimate of the prompt tokens a request of `contextBytes` will consume:
    /// about 4 bytes per token, plus the configured max output tokens.
    /// - Input: `contextBytes` — Int, `maxOutputTokens` — Int?
    /// - Output: Int
    /// - What: Estimate of the prompt tokens a request of `contextBytes` will consume: about 4 bytes per token, plus the configured max output tokens.
    /// - Dependencies: нет
    package static func estimatedTokens(contextBytes: Int, maxOutputTokens: Int? = nil) -> Int {
        let prompt = max(1, contextBytes / 4)
        return prompt + (maxOutputTokens ?? 0)
    }
}

/// A single limit scope's live budget state, exposed for the settings UI
/// (“online accounting”: which API key is active, how much of the minute's
/// allowance remains).
package struct QuotaScopeStatus: Equatable {
    package let scopeKey: String
    package let kind: QuotaScopeKind
    /// Seconds until the current window resets (0 = fresh window).
    package let resetSeconds: Int
    /// Remaining requests this window (nil = unlimited).
    package let remainingRequests: Int?
    /// Remaining tokens this window (nil = unlimited).
    package let remainingTokens: Int?

    package init(scopeKey: String, kind: QuotaScopeKind, resetSeconds: Int, remainingRequests: Int? = nil, remainingTokens: Int? = nil) {
        self.scopeKey = scopeKey
        self.kind = kind
        self.resetSeconds = resetSeconds
        self.remainingRequests = remainingRequests
        self.remainingTokens = remainingTokens
    }

}

package enum QuotaScopeKind: String, Equatable {
    case provider
    case model
    case apiKey
}

/// Human-readable wait message the app writes to the chat while it waits:
/// “Rate limit 10 req/min reached — waiting…” / “Token quota 250000/min
/// reached — waiting…”. Localized for the app's selected language (all 10
/// languages). Pure formatting, fully testable — `language` defaults to the
/// current runtime language so callers never have to pass it.
package enum QuotaWaitMessage {
    /// - Input: лимит, секунды ожидания, язык.
    /// - Output: локализованное сообщение о достижении лимита запросов.
    /// - What: берёт шаблон и подставляет значения.
    /// - Dependencies: `AppLocalization.string`, `LocalizationRuntime`.
    package static func requestLimit(limit: Int, waitSeconds: Int,
                             language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        let template = AppLocalization.string(
            forEnglish: "Rate limit %@ requests/min reached — waiting %@s",
            language: language
        )
        return String(format: template, String(limit), String(waitSeconds))
    }

    /// - Input: квота, секунды ожидания, язык.
    /// - Output: локализованное сообщение о квоте токенов.
    /// - What: берёт шаблон и подставляет значения.
    /// - Dependencies: `AppLocalization.string`, `LocalizationRuntime`.
    package static func tokenQuota(quota: Int, waitSeconds: Int,
                           language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        let template = AppLocalization.string(
            forEnglish: "Token quota %@/min reached — waiting %@s",
            language: language
        )
        return String(format: template, String(quota), String(waitSeconds))
    }

    /// - Input: секунды ожидания, язык.
    /// - Output: локализованное сообщение об исчерпании ключей.
    /// - What: берёт шаблон и подставляет значение.
    /// - Dependencies: `AppLocalization.string`, `LocalizationRuntime`.
    package static func allKeysExhausted(waitSeconds: Int,
                                 language: AppLanguage = LocalizationRuntime.currentLanguage) -> String {
        let template = AppLocalization.string(
            forEnglish: "All API keys exhausted — waiting %@s",
            language: language
        )
        return String(format: template, String(waitSeconds))
    }
}
