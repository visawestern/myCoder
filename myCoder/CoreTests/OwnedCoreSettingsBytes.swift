import Foundation
import Synchronization
@testable import MyCoderCore

/// Own one test's raw JSON bytes without creating or reading a preference domain.
/// The production decoder/encoder/CRUD is still used by every consumer test.
final class OwnedCoreSettingsBytes {
    private let values = Mutex<[String: Data]>([:])

    /// - Input: one new explicitly owned fixture.
    /// - Output: byte access retaining only this fixture, with no CF calls.
    /// - What: model existing key/read/write semantics, never fake JSON logic.
    /// - Dependencies: RawSettingsDataAccess and private Mutex dictionary.
    static func make() -> RawSettingsDataAccess {
        let owner = OwnedCoreSettingsBytes()
        return .init(read: { key in owner.values.withLock { $0[key] } },
                     write: { data, key in owner.values.withLock { $0[key] = data } })
    }
}
