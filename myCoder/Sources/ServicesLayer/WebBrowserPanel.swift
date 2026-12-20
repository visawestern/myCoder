import Foundation

import MyCoderCore
import MyCoderStorage
/// Идентификатор вкладки браузера, показываемой в мини-касте чата.
/// Тройка (provider, project, chat) владеет вкладкой. nil сохраняет её
/// прежний ключ; назначенный tabID отличает соседнюю вкладку того же чата.
package struct WebBrowserPanelConfig: Equatable {
    package let providerID: String
    package let providerName: String
    package let projectID: String
    package let chatID: String
    package let tabID: UUID?

    package init(providerID: String, providerName: String, projectID: String, chatID: String, tabID: UUID? = nil) {
        self.providerID = providerID
        self.providerName = providerName
        self.projectID = projectID
        self.chatID = chatID
        self.tabID = tabID
    }
}
