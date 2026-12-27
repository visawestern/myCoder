import Foundation

/// Opaque, local prepared-connection and observed-write identity; not a page
/// lease or permission to change history. Only the scalar epoch is retained.
package struct LocalHistoryNavigatorMetadataEpoch: Equatable, Sendable {
    fileprivate let generation: DatabaseStartupReadReceipt
    fileprivate let stamp: PassiveVisualHistoryReadStamp
}

extension DatabaseManager {
    /// - Input: actual prepared local database.
    /// - Output: bounded exact scalar read epoch, or nil.
    /// - What: no message/page payload, COUNT, file access or write. Unknown or
    ///   replaced SQLite identity cannot distinguish a metadata-only update.
    /// - Dependencies: existing serialized passive read snapshot and write stamp.
    package func navigatorMetadataReadEpoch() -> LocalHistoryNavigatorMetadataEpoch? {
        guard let generation = startupReadReceipt else { return nil }
        do {
            return try withPassiveVisualSnapshot(generation: generation) { _, stamp in
                LocalHistoryNavigatorMetadataEpoch(generation: generation, stamp: stamp)
            }
        } catch {
            return nil
        }
    }
}
