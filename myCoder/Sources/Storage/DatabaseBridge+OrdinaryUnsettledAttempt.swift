import Foundation

/// A denial-only same-chat receipt; not an authorization to send or a
/// recovered wire attempt. Callers still recheck their own mode/visit.
package struct OrdinaryUnsettledWireAttemptReceipt: Sendable {
    package let scope: OrdinaryStoredHistoryScope
    package let hasUnsettledAttempt: Bool
}

extension DatabaseBridge {
    /// - Input: exact captured chat/directory and prepared database generation.
    /// - Output: exact persisted owner and whether an earlier ordinary header is unresolved, or an explicit error.
    /// - What: resolve and read off the UI actor; never load message bodies or repair old execution.
    /// - Dependencies: DatabaseManager.readOrdinaryHistoryScope, hasUnsettledOrdinaryWireAttempt.
    package func prepareUnsettledOrdinaryWireAttempt(sessionID: String, expectedDirectory: String,
        expectedGeneration: DatabaseStartupReadReceipt) async throws -> OrdinaryUnsettledWireAttemptReceipt {
        try Task.checkCancellation()
        let manager = db
        let receipt: OrdinaryUnsettledWireAttemptReceipt = try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    let scope = try manager.readOrdinaryHistoryScope(sessionID: sessionID,
                        expectedDirectory: expectedDirectory, expectedGeneration: expectedGeneration)
                    let held = try manager.hasUnsettledOrdinaryWireAttempt(owner: scope.owner,
                                                                           expectedStorage: scope.storage)
                    continuation.resume(returning: .init(scope: scope, hasUnsettledAttempt: held))
                } catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        guard manager.startupReadReceipt == expectedGeneration else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
        return receipt
    }

    /// - Input: exact captured owner and prepared storage stamp.
    /// - Output: a bounded denial-only current header check, or explicit SQL/stale error.
    /// - What: recheck a nonordinary or pre-claim dispatch without reading old raw history.
    /// - Dependencies: DatabaseManager.hasUnsettledOrdinaryWireAttempt.
    package func hasUnsettledOrdinaryWireAttempt(owner: OrdinaryStoredHistoryOwner,
                                                expectedStorage: LocalCommandStorageStamp) throws -> Bool {
        try db.hasUnsettledOrdinaryWireAttempt(owner: owner, expectedStorage: expectedStorage)
    }
}
