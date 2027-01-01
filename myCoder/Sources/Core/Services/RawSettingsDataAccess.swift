import Foundation

/// An explicitly supplied byte owner for JSON settings consumers. It stores no
/// credentials or model state itself and never chooses a preference domain.
package struct RawSettingsDataAccess {
    private let read: (String) -> Data?
    private let write: (Data, String) -> Void

    /// - Input: existing owner-bound read and write closures.
    /// - Output: a synchronous raw Data access path.
    /// - What: let the actual JSON algorithms run against an explicitly selected owner.
    /// - Dependencies: Foundation Data; caller owns persistence and lifetime.
    package init(read: @escaping (String) -> Data?, write: @escaping (Data, String) -> Void) {
        self.read = read
        self.write = write
    }

    /// - Input: exact existing JSON key.
    /// - Output: that owner's raw bytes or absence.
    /// - What: no ambient defaults or silent fallback reads.
    /// - Dependencies: supplied read closure.
    package func data(forKey key: String) -> Data? { read(key) }

    /// - Input: new JSON bytes and exact existing key.
    /// - Output: none.
    /// - What: preserve the original byte storage boundary.
    /// - Dependencies: supplied write closure.
    package func set(_ data: Data, forKey key: String) { write(data, key) }

    /// - Input: the existing explicit production defaults owner.
    /// - Output: exact same-domain raw Data adapter.
    /// - What: no schema/key/domain migration or fallback; existing callers retain behavior.
    /// - Dependencies: current UserDefaults data/set methods.
    static func userDefaults(_ defaults: UserDefaults) -> Self {
        .init(read: { defaults.data(forKey: $0) }, write: { data, key in defaults.set(data, forKey: key) })
    }
}
