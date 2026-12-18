import Foundation

import MyCoderCore
import MyCoderStorage
/// Canonical UserDefaults identity for myCoder: `com.mycoder.*`.
package enum MyCoderDefaults {
    /// - Input: `suffix` — хвост ключа.
    /// - Output: полный bundle-ключ.
    /// - What: делегирует `MyCoderPaths.bundleKey`.
    /// - Dependencies: `MyCoderPaths.bundleKey`.
    package static func key(_ suffix: String) -> String {
        MyCoderPaths.bundleKey(suffix)
    }

    /// - Input: хвост ключа и defaults.
    /// - Output: сохранённая строка или nil.
    /// - What: читает по полному ключу.
    /// - Dependencies: `key`.
    package static func string(_ suffix: String, in defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(suffix))
    }

    /// - Input: значение, хвост ключа, defaults.
    /// - Output: нет.
    /// - What: пишет строку по полному ключу.
    /// - Dependencies: `key`.
    package static func set(_ value: String, _ suffix: String, in defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: key(suffix))
    }
}
