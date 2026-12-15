import Foundation

import MyCoderCore
import MyCoderStorage
/// Идентификатор вкладки браузера, показываемой в мини-касте чата.
/// Тройка (provider, project, chat) маппится 1:1 на вкладку AntiBrowser
/// (`AntiBrowserTabManager.makeKey`): у каждого чата своя вкладка, и при
/// повторном входе в чат вкладка переиспользуется.
package struct WebBrowserPanelConfig: Equatable {
    package let providerID: String
    package let providerName: String
    package let projectID: String
    package let chatID: String

    package init(providerID: String, providerName: String, projectID: String, chatID: String) {
        self.providerID = providerID
        self.providerName = providerName
        self.projectID = projectID
        self.chatID = chatID
    }
}
