import Foundation
import MyCoderCore
import MyCoderStorage

/// Read-only request from a real, newly created local opening. The active
/// store does not own the passive presentation policy or viewport authority.
package struct PassiveLocalOpeningReadRequest: Equatable, Sendable {
    package let sessionID: String
    package let openingID: UUID
    package let hydrationVisitID: UUID

    package init(sessionID: String, openingID: UUID, hydrationVisitID: UUID) {
        self.sessionID = sessionID
        self.openingID = openingID
        self.hydrationVisitID = hydrationVisitID
    }
}

/// Temporary evidence for the exact canonical read already performed.
/// The original lite rows are retained only until the passive first-body
/// check. The count is from the existing local history count query.
package struct PassiveLocalOpeningReadResult: Sendable {
    package let request: PassiveLocalOpeningReadRequest
    package let read: PassiveOpeningTailRead
    package let totalMessageCount: Int
}

extension MessageStore {
    /// - Input: optional passive request, actual local read parameters and current store.
    /// - Output: nil for ordinary canonical reader, or the existing bounded read plus witness.
    /// - What: only an exact owned, blank cold opening uses the witness-bearing SELECT.
    ///   Never reread on missing witness; canonical repair, retention and navigation stay unchanged.
    /// - Dependencies: opening identity, local DatabaseBridge and existing history protections.
    func readPassiveLocalOpeningIfOwned(
        _ request: PassiveLocalOpeningReadRequest?, sessionID: String, limit: Int?, deferNavigator: Bool
    ) -> PassiveOpeningTailRead? {
        guard let request, deferNavigator, limit == ChatWindowLogic.initialTail,
              ownsPassiveLocalOpening(request, sessionID: sessionID),
              let limit, let bridge = dbBridge as? DatabaseBridge,
              protectedHistoryIDs(sessionID: sessionID).isEmpty else { return nil }
        if let feed = feeds[sessionID] {
            guard feed.messages.isEmpty, feed.detachedStreaming.isEmpty, !feed.hasNewerMessages,
                  feed.windowStart == nil, feed.navigatorIndex.isEmpty else { return nil }
        }
        return bridge.loadPassiveOpeningTail(sessionId: sessionID, take: limit)
    }

    /// - Input: original optional read and exact final canonical local feed after normal loading.
    /// - Output: read-only fresh completion or nil without affecting the operational result.
    /// - What: preserve original count and messages; repaired, merged, detached, protected
    ///   or stale data cannot authorize pre-mount hiding. The UI still verifies full lite payload.
    /// - Dependencies: existing opening identity, protection and local connection generation.
    func finishPassiveLocalOpeningIfOwned(
        _ request: PassiveLocalOpeningReadRequest?, read: PassiveOpeningTailRead?, sessionID: String,
        totalCount: Int, wasCold: Bool, retainedIDs: Set<String>
    ) -> PassiveLocalOpeningReadResult? {
        guard let request, let read, let witness = read.witness, wasCold, retainedIDs.isEmpty,
              ownsPassiveLocalOpening(request, sessionID: sessionID),
              !hasUnsavedHistoryChanges, protectedHistoryIDs(sessionID: sessionID).isEmpty,
              let bridge = dbBridge as? DatabaseBridge,
              bridge.db.startupReadReceipt == witness.databaseGeneration,
              witness.sessionID.utf8.elementsEqual(sessionID.utf8),
              totalCount >= read.messages.count, totalCount <= 250,
              !read.messages.isEmpty, InterruptedTurnRepairLogic.changedIDs(in: read.messages).isEmpty,
              let feed = feeds[sessionID], feed.detachedStreaming.isEmpty, !feed.hasNewerMessages,
              feed.messages.count == read.messages.count,
              zip(feed.messages, read.messages).allSatisfy({ $0.0.id.utf8.elementsEqual($0.1.id.utf8) })
        else { return nil }
        return .init(request: request, read: read, totalMessageCount: totalCount)
    }

    /// - Input: exact request identity from local opening owner.
    /// - Output: true only during that still-active local load, not a cached visit.
    /// - What: compare byte-exact chat and hydration/operation tokens.
    /// - Dependencies: openingHistoryID, loadingSessionID and currentSessionID.
    private func ownsPassiveLocalOpening(_ request: PassiveLocalOpeningReadRequest, sessionID: String) -> Bool {
        !Task.isCancelled && request.sessionID.utf8.elementsEqual(sessionID.utf8)
            && currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true
            && loadingSessionID?.utf8.elementsEqual(sessionID.utf8) == true
            && openingHistoryID == request.openingID && partsHydrationVisitID == request.hydrationVisitID
            && !streamingSessionIDs.contains(sessionID)
    }
}
