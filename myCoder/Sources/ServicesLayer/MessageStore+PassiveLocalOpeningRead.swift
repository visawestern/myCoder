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
    package let storageEpoch: LocalHistoryNavigatorMetadataEpoch?

    package init(request: PassiveLocalOpeningReadRequest, read: PassiveOpeningTailRead,
                 totalMessageCount: Int, storageEpoch: LocalHistoryNavigatorMetadataEpoch? = nil) {
        self.request = request
        self.read = read
        self.totalMessageCount = totalMessageCount
        self.storageEpoch = storageEpoch
    }

    /// A long chat can prove the ten complete groups from this bounded raw tail alone.
    /// A split group or insufficient user anchors stays on the ordinary inline path.
    package var isBoundedLazyOpening: Bool {
        totalMessageCount > 250 && storageEpoch != nil
            && read.witness?.limit == ChatWindowLogic.initialTail
            && read.messages.count == ChatWindowLogic.initialTail
            && read.messages.first?.role == .user
            && read.messages.lazy.filter { $0.role == .user }.prefix(11).count == 11
    }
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
        totalCount: Int, wasCold: Bool, retainedIDs: Set<String>,
        canonicalEpoch: OpeningNavigatorCanonicalEpoch?
    ) -> PassiveLocalOpeningReadResult? {
        guard let request, let read, let witness = read.witness, wasCold, retainedIDs.isEmpty,
              ownsPassiveLocalOpening(request, sessionID: sessionID),
              !hasUnsavedHistoryChanges, protectedHistoryIDs(sessionID: sessionID).isEmpty,
              let bridge = dbBridge as? DatabaseBridge,
              bridge.db.startupReadReceipt == witness.databaseGeneration,
              witness.sessionID.utf8.elementsEqual(sessionID.utf8),
              totalCount >= read.messages.count,
              !read.messages.isEmpty, InterruptedTurnRepairLogic.changedIDs(in: read.messages).isEmpty,
              let feed = feeds[sessionID], feed.detachedStreaming.isEmpty, !feed.hasNewerMessages,
              feed.messages.count == read.messages.count,
              zip(feed.messages, read.messages).allSatisfy({ $0.0.id.utf8.elementsEqual($0.1.id.utf8) })
        else { return nil }
        if totalCount <= 250 {
            return .init(request: request, read: read, totalMessageCount: totalCount)
        }
        guard let canonicalEpoch, canonicalEpoch.bridge == ObjectIdentifier(bridge) else { return nil }
        let result = PassiveLocalOpeningReadResult(request: request, read: read,
            totalMessageCount: totalCount, storageEpoch: canonicalEpoch.storage)
        guard result.isBoundedLazyOpening,
              captureOpeningNavigatorCanonicalEpoch() == canonicalEpoch else { return nil }
        return result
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

extension MessageStore {
    /// - Input: a selection change to an already loaded local chat.
    /// - Output: at most one lite page, scoped to this visit and database version.
    /// - What: read once during selection. Never fetch another page or hydrate tool results in a view body.
    /// - Dependencies: the same bounded, positional SQLite reader as a cold start.
    @MainActor
    package func readReturningTail(sessionID: String) -> PassiveLocalOpeningReadResult? {
        guard let bridge = dbBridge as? DatabaseBridge,
              returningTailEligible(sessionID, visit: partsHydrationVisitID),
              let epoch = passiveOpeningStorageEpoch else { return nil }
        let request = PassiveLocalOpeningReadRequest(sessionID: sessionID, openingID: UUID(),
                                                    hydrationVisitID: partsHydrationVisitID)
        let read = bridge.loadPassiveOpeningTail(sessionId: sessionID, take: ChatWindowLogic.initialTail)
        let result = PassiveLocalOpeningReadResult(request: request, read: read,
            totalMessageCount: visibleTotalMessageCount, storageEpoch: epoch)
        guard result.isBoundedLazyOpening, passiveOpeningStorageEpoch == epoch else { return nil }
        return result
    }

    /// - Input: selected chat and hydration visit. - Output: original, unprotected local tail only.
    /// - What: reject middle windows, active replies, writes and partial groups.
    /// - Dependencies: current feed and navigation readiness.
    @MainActor
    private func returningTailEligible(_ chat: String, visit: UUID) -> Bool {
        let raw = messages
        guard openingHistoryID == nil, !isLoadingMessages, !isLoadingOlder, !isPagingOlder, !hasNewerMessages,
              hasCompletedPassiveLocalHistory(sessionID: chat, visitID: visit),
              passiveLocalNavigatorReady, !hasUnsavedHistoryChanges, !streamingSessionIDs.contains(chat),
              let feed = feeds[chat], feed.detachedStreaming.isEmpty,
              let start = feed.windowStart, start > 0, visibleTotalMessageCount > 250,
              raw.count == ChatWindowLogic.initialTail, raw.first?.role == .user,
              raw.lazy.filter({ $0.role == .user }).prefix(11).count == 11 else { return false }
        return passiveStructuralProtectedHistoryIDs(sessionID: chat, visitID: visit)?.isEmpty == true
    }

    /// - Input: one scoped selection read and the current scene and feed.
    /// - Output: exact pre-mount coverage or nil.
    /// - What: validate after selection notifications without issuing another message query.
    /// - Dependencies: storage epoch, same visit and exact lite payloads.
    @MainActor
    package func verifiedReturningTail(_ result: PassiveLocalOpeningReadResult,
                                       scope: PassiveFreshOpeningIntent.Scope, revision: UUID,
                                       conditions: PassiveFreshOpeningIntent.Conditions,
                                       bridge: DatabaseBridge) -> PassiveFreshOpeningIntent.Proof? {
        let raw = messages
        guard conditions.isLocal, conditions.hasCachedOrMergedRows, !conditions.hasPublishedNonemptyBody,
              !conditions.hasInteraction, !conditions.hasFocusOrSeek, !conditions.hasLiveOrUnsavedRows,
              result.request.sessionID.utf8.elementsEqual(scope.owner.chatID.utf8),
              result.request.hydrationVisitID == scope.hydrationVisitID,
              result.request.openingID == scope.openingID, result.totalMessageCount == visibleTotalMessageCount,
              returningTailEligible(scope.owner.chatID, visit: scope.hydrationVisitID), dbBridge === bridge,
              result.isBoundedLazyOpening, let witness = result.read.witness,
              result.storageEpoch == passiveOpeningStorageEpoch, bridge.db.startupReadReceipt == witness.databaseGeneration,
              let coverage = PassiveStructuralSpanReceipt.validateFreshOpeningTail(
                read: result.read, raw: raw, displayed: ChatFeedRenderLogic.snapshot(from: raw), owner: scope.owner,
                projectRoot: scope.projectRoot, revision: revision, protectedIDs: [], returningToResidentTail: true),
              !coverage.hiddenDisplayedIDs.isEmpty else { return nil }
        return .init(scope: scope, sourceRevision: revision, databaseGeneration: witness.databaseGeneration,
                     coverage: coverage)
    }
}
