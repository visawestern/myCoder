import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebCaptchaPresentationAction: Equatable {
    case showSolver
    case dismissSolver
    case none
}

package enum WebCaptchaPresentationLogic {
    package static func action(for event: WebChatEvent) -> WebCaptchaPresentationAction {
        switch event {
        case .captchaDetected:
            return .showSolver
        case .final, .error, .loggedOut,
             .iterationLimitReached, .approvalRequired,
             .modelInjectionFailed, .effortInjectionFailed:
            return .dismissSolver
        default:
            return .none
        }
    }
}
