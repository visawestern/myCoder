import Foundation
import Synchronization

private final class OrdinaryHistoryReadCancellation: Sendable {
    let flag = Mutex(false)
}

extension DatabaseBridge {
    /// Reads one exact owner's persisted ordinary history off the UI actor.
    /// The caller captures the storage stamp and live turn before awaiting and
    /// rechecks both before dispatch. Never uses UI feeds, other chats, or a
    /// fallback when the database is unavailable.
    /// - Input: Captured exact chat owner and prepared storage stamp.
    /// - Output: Complete owner-bound history or a thrown failure/cancellation.
    /// - What: Read on the storage queue without treating failure as an empty history.
    /// - Dependencies: DatabaseManager.readOrdinaryStoredHistory, checked continuation.
    package func prepareOrdinaryStoredHistoryForSend(
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp
    ) async throws -> OrdinaryStoredHistorySnapshot {
        try Task.checkCancellation()
        let manager = db
        let cancellation = OrdinaryHistoryReadCancellation()
        do {
            let snapshot = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<OrdinaryStoredHistorySnapshot, Error>) in
                    manager.queue.async {
                        guard !cancellation.flag.withLock({ $0 }) else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        do {
                            let value = try manager.readOrdinaryStoredHistory(owner: owner,
                                                                             expectedStorage: expectedStorage,
                                                                             includeOrdinaryWireLedger: true)
                            continuation.resume(returning: value)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                // Do not interrupt the shared connection. A read already
                // running may finish; the suspended caller won't use it.
                cancellation.flag.withLock { $0 = true }
            }
            try Task.checkCancellation()
            guard manager.startupReadReceipt == expectedStorage.generation else {
                throw OrdinaryStoredHistoryReadError.storageChanged
            }
            return snapshot
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }
}
