import Foundation

import MyCoderCore
import MyCoderStorage
/// Keeps the user's explicit chat-input choices (provider/model) sticky across
/// restarts and server reconnects: a temporary fallback must never overwrite
/// the preference, and the preference is restored as soon as it is available.
package enum SelectionRestoreLogic {

    /// Returns the provider that should be selected, or nil when no change is needed.
    /// - Input: `preferred` — String, `current` — String, `options` — [String]
    /// - Output: String?
    /// - What: Returns the provider that should be selected, or nil when no change is needed.
    /// - Dependencies: нет
    package static func resolvedProviderID(preferred: String, current: String, options: [String]) -> String? {
        guard !preferred.isEmpty, preferred != current, options.contains(preferred) else { return nil }
        return preferred
    }

    /// - Input: `preferred`; `current`; `options` — допустимые id.
    /// - Output: согласованный id или nil, если допустимого нет.
    /// - What: восстанавливает выбор из предпочтения, текущего значения и списка.
    /// - Dependencies: `resolvedProviderID`.
    package static func resolvedModelID(preferred: String, current: String, options: [String]) -> String? {
        resolvedProviderID(preferred: preferred, current: current, options: options)
    }
}
