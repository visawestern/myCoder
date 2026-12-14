import Foundation
import MyCoderCore
import MyCoderStorage

/// Errors that can occur during web chat operations.
package enum WebChatError: LocalizedError {
    case modelNotFound(String)
    case modeNotFound(String)
    case effortNotFound(String)
    case modelInjectionFailed(String)
    case effortInjectionFailed(String)
    case selectorNotFound(String)
    case responseTimeout
    case noModelSelector
    case noSession
    case captchaResolutionTimedOut
    case captchaResolutionAborted
    case sessionLoggedOut
    case remoteChatBindingFailed(String)
    case providerLimitReached(String)
    /// Kimi limit/overload surfaced mid-wait: the outer loop re-checks the
    /// page and routes to switch / dismiss-retry — never a fatal error.
    case kimiInterrupted

    package var errorDescription: String? {
        switch self {
        case .modelNotFound(let m): return "Model '\(m)' not found in web UI"
        case .modeNotFound(let m): return "Mode '\(m)' not found in web UI"
        case .effortNotFound(let e): return "Effort level '\(e)' not found"
        case .modelInjectionFailed(let message): return message
        case .effortInjectionFailed(let message): return message
        case .selectorNotFound(let selector): return "Browser element was not found: \(selector)"
        case .responseTimeout: return "The browser did not confirm a new response after submit. The message may not have been sent; check the web page/session and retry."
        case .noModelSelector: return "No model selector configured for this vendor"
        case .noSession: return "No active web session"
        case .captchaResolutionTimedOut: return "Captcha was not solved before the browser wait timed out. Retry after completing it."
        case .captchaResolutionAborted: return "Captcha resolution was aborted because the browser session was logged out."
        case .sessionLoggedOut: return "The browser session was logged out."
        case .remoteChatBindingFailed(let message): return message
        case .providerLimitReached(let message): return message
        case .kimiInterrupted: return "Kimi reported a limit while waiting; the turn continues after handling it."
        }
    }
}
