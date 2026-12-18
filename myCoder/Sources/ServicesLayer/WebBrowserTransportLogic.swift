import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebBrowserTransportLogic {
    package enum NavigationOutcome: Equatable {
        case ready
        case timedOut
    }

    package static let navigationTimeoutMessage =
        "The browser page did not become ready before the navigation timeout."

    /// - Input: `documentReady`.
    /// - Output: `.ready` или `.timedOut`.
    /// - What: переводит флаг готовности документа в итог навигации.
    /// - Dependencies: `NavigationOutcome`.
    package static func navigationOutcome(documentReady: Bool) -> NavigationOutcome {
        documentReady ? .ready : .timedOut
    }
}

package enum WebCookieRestoreLogic {
    package struct Attributes: Equatable {
        package let secure: Bool
        package let httpOnly: Bool

        package init(secure: Bool, httpOnly: Bool) {
            self.secure = secure
            self.httpOnly = httpOnly
        }
    }

    /// - Input: `cookie` — браузерная cookie.
    /// - Output: атрибуты secure/httpOnly.
    /// - What: адаптирует cookie к сетевому запросу.
    /// - Dependencies: `BrowserCookie`, `Attributes`.
    package static func attributes(for cookie: BrowserCookie) -> Attributes {
        Attributes(secure: cookie.secure, httpOnly: cookie.httpOnly)
    }
}
