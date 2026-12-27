import Foundation

/// This scene holds only a weak pool and exact cancellation identity.
/// No callback/lease is retained beyond the pool's bounded native ack expiry.
@MainActor
final class PassiveLazyIdleReturnSubscription {
    private weak var pool: RenderedTextViewPool?
    private var ownerID: UUID?
    private var observationID: UUID?

    /// - Input: one successful scoped observer registration. - Output: replace old token only.
    /// - What: no lease retention. - Dependencies: exact pool and UUID cancellation.
    func install(pool: RenderedTextViewPool, ownerID: UUID, observationID: UUID) {
        cancel()
        self.pool = pool
        self.ownerID = ownerID
        self.observationID = observationID
    }

    /// - Input: scene input/source change/disposal. - Output: retire only own observer.
    /// - What: expired or superseded tokens cannot retire a later observer.
    /// - Dependencies: original weak pool, owner and observation ID.
    func cancel() {
        if let ownerID, let observationID { pool?.cancelScopedDetachedReturns(ownerID: ownerID, observationID: observationID) }
        pool = nil
        ownerID = nil
        observationID = nil
    }
}
