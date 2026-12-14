import Foundation
import MyCoderCore
import MyCoderStorage

/// Canonical UserDefaults identity for myCoder: `com.mycoder.*`.
package enum MyCoderDefaults {
    package static func key(_ suffix: String) -> String {
        MyCoderPaths.bundleKey(suffix)
    }

    package static func string(_ suffix: String, in defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(suffix))
    }

    package static func set(_ value: String, _ suffix: String, in defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: key(suffix))
    }
}
