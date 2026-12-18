import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendButtonActivationLogic {
    /// The composer action stays available while a turn is running: the
    /// message is queued instead of sent immediately (user directive: extra
    /// messages must be enqueueable while the model is busy).
    /// - Input: `canSend` — Bool, `isLoading` — Bool
    /// - Output: Bool
    /// - What: The composer action stays available while a turn is running: the message is queued instead of sent immediately (user directive: extra messages must be enqueueable while the model is busy).
    /// - Dependencies: нет
    package static func canInvokeSend(canSend: Bool, isLoading: Bool) -> Bool {
        canSend
    }

    /// A queued message may be forced out while the current turn runs.
    /// - Input: `canSend` — Bool, `isLoading` — Bool
    /// - Output: Bool
    /// - What: A queued message may be forced out while the current turn runs.
    /// - Dependencies: нет
    package static func canInvokeQueue(canSend: Bool, isLoading: Bool) -> Bool {
        canSend || isLoading
    }
}
