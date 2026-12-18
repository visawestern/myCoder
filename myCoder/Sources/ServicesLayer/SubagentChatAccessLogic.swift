import Foundation

import MyCoderCore
import MyCoderStorage
/// Who may write into a chat. A sub-agent chat is driven by the parent
/// agent's tool loop: the user reads it, but a message typed there would race
/// the parent's own writes into the same transcript. The rule is deterministic
/// and is enforced on every send path, not only in the composer.
package enum SubagentChatAccessLogic {

    ///   so the rule survives a parent that is not loaded in memory.
    /// - Input: one chat.
    /// - Output: true when the chat is a sub-agent child.
    /// - What: ownership is stored on the session itself (`parentSessionID`),
    /// - Dependencies: ChatSession.parentSessionID
    package static func isReadOnly(_ session: ChatSession?) -> Bool {
        guard let session else { return false }
        return session.parentSessionID != nil
    }

    /// - Input: the chat the composer would send into (nil = start screen).
    /// - Output: true when typing/sending is allowed.
    /// - What: the start screen (no chat yet) stays writable.
    /// - Dependencies: isReadOnly
    package static func canCompose(_ session: ChatSession?) -> Bool {
        !isReadOnly(session)
    }
}
