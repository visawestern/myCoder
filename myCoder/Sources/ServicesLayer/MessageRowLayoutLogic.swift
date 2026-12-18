import Foundation

import MyCoderCore
import MyCoderStorage
/// Telegram-style chat layout: user messages hug the trailing edge with a
/// width-capped bubble and their action bar attached right under the bubble;
/// assistant/system messages stay on the leading side at full width.
package enum MessageRowLayoutLogic {
    package static let userBubbleMaxWidth: CGFloat = 480
    package static let actionBarSpacing: CGFloat = 4

    /// - Input: `role` — роль автора сообщения.
    /// - Output: true для сообщений пользователя.
    /// - What: пользовательские строки прижимаются к правому краю.
    /// - Dependencies: `MessageRole`.
    package static func isTrailing(role: MessageRole) -> Bool {
        role == .user
    }
}
