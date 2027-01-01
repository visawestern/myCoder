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

    /// - Input: two panel configurations with immutable owner identifiers.
    /// - Output: true for the same exact tab and unchanged display label.
    /// - What: reject normalized owner aliases in controls and preview reuse.
    /// - Dependencies: UTF-8 byte comparison, UUID.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.providerID.utf8.elementsEqual(rhs.providerID.utf8)
            && lhs.projectID.utf8.elementsEqual(rhs.projectID.utf8)
            && lhs.chatID.utf8.elementsEqual(rhs.chatID.utf8)
            && lhs.tabID == rhs.tabID
            && lhs.providerName == rhs.providerName
    }
}
