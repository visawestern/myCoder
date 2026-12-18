import Foundation

import MyCoderCore
import MyCoderStorage
/// When a message sent while a turn is running becomes an expected task
/// instead of a plain queue entry. Only the orchestrator mode triages: in
/// every other mode the existing message queue keeps its behaviour.
package enum ExpectedTaskIntakeLogic {

    /// - Input: whether a turn is running and the effective context mode.
    /// - Output: true when the orchestrator should receive the directive.
    /// - What: busy + orchestrator is the only intake path
    /// - Dependencies: ContextMode
    package static func shouldCreateExpectedTask(isLoading: Bool, mode: ContextMode) -> Bool {
        isLoading && mode == .orchestrator
    }
}

/// Effective limits for the orchestrator intake, clamped from stored
/// settings. Defaults apply when nothing is configured.
package struct ExpectedTaskLimits: Equatable {
    package let maxParallel: Int
    package let maxPerChat: Int
    package let verifyRequired: Bool

    package init(maxParallel: Int, maxPerChat: Int, verifyRequired: Bool) {
        self.maxParallel = maxParallel
        self.maxPerChat = maxPerChat
        self.verifyRequired = verifyRequired
    }

    package static let `default` = ExpectedTaskLimits(maxParallel: 3, maxPerChat: 8, verifyRequired: true)

    /// - Input: raw optional settings.
    /// - Output: clamped limits (1…5 parallel, 1…50 per chat, verify on by default).
    /// - What: clamps stored values into supported ranges
    /// - Dependencies: ExpectedTaskLimits
    package static func resolved(maxParallel: Int?,
                         maxPerChat: Int?,
                         verifyRequired: Bool?) -> ExpectedTaskLimits {
        ExpectedTaskLimits(
            maxParallel: min(max(maxParallel ?? 3, 1), 5),
            maxPerChat: min(max(maxPerChat ?? 8, 1), 50),
            verifyRequired: verifyRequired ?? true
        )
    }
}
