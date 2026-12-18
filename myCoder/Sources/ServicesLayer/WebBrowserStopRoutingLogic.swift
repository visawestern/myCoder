import Foundation

import MyCoderCore
import MyCoderStorage
package enum WebBrowserStopRoutingLogic {
    /// - Input: id проекта, чата, провайдера и активной сессии.
    /// - Output: ключ экземпляра web-браузера из этих четырёх полей.
    /// - What: собирает ключ, по которому останавливается нужный браузер.
    /// - Dependencies: `WebBrowserInstanceKey`.
    package static func targetKey(projectID: String,
                          chatID: String,
                          providerID: String,
                          activeSessionID: String) -> WebBrowserInstanceKey {
        WebBrowserInstanceKey(
            projectID: projectID,
            chatID: chatID,
            providerID: providerID,
            activeSessionID: activeSessionID
        )
    }
}
