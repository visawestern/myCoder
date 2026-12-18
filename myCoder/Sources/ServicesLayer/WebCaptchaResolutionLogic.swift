import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebCaptchaResolutionAction: Equatable {
    case wait
    case resume
    case abort
}

package enum WebCaptchaResolutionLogic {
    /// - Input: `state` — состояние web-сессии.
    /// - Output: `.wait`, `.resume` или `.abort`.
    /// - What: капча ждёт решения, подключение продолжает, выход и лимит прерывают.
    /// - Dependencies: `WebSessionState`, `WebCaptchaResolutionAction`.
    package static func action(for state: WebSessionState) -> WebCaptchaResolutionAction {
        switch state {
        case .captchaRequired:
            return .wait
        case .connected:
            return .resume
        case .loggedOut:
            return .abort
        case .limitReached:
            // A quota/paywall page never resolves by waiting — abort the
            // turn with an honest error instead of polling it.
            return .abort
        case .unknown:
            return .wait
        }
    }
}
