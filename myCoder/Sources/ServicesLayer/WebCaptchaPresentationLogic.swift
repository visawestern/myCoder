import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebCaptchaPresentationAction: Equatable {
    case showSolver
    case dismissSolver
    case none
}

package enum WebCaptchaPresentationLogic {
    /// - Input: `event` — событие web-чата.
    /// - Output: что делать с окном капчи: показать, закрыть или ничего.
    /// - What: капча открывает solver, финал/ошибка/выход/лимит его закрывают.
    /// - Dependencies: `WebChatEvent`, `WebCaptchaPresentationAction`.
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
