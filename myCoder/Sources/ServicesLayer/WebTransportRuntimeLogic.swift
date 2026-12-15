import Foundation

import MyCoderCore
import MyCoderStorage
/// Единственный производственный транспорт myCoder — AntiBrowser
/// (CDP 9222 + REST 5390). Поле `WebTransport` в конфиге осталось от прежней
/// конфигурации со встроенным браузером; фактический движок всегда один,
/// поэтому метки честно отражают AntiBrowser.
package enum WebTransportRuntimeLogic {
    package static func effectiveTransport(for requested: WebTransport) -> WebTransport {
        .cdpCookies
    }

    package static func label(for requested: WebTransport) -> String {
        switch requested {
        case .playwrightMCP, .cdpCookies:
            return "AntiBrowser (CDP + REST)"
        }
    }
}
