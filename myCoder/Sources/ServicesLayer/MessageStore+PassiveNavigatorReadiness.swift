import Foundation
import MyCoderStorage

/// Evidence for the completed original local read of a retained scene feed.
/// The old visit is recorded, but it is not authority in the next selection.
struct PassiveLocalHistoryCompletion: Equatable, Sendable {
    let session: Data
    let bridge: ObjectIdentifier
    let generation: DatabaseStartupReadReceipt
    let readVisit: UUID
    let openingID: UUID?
}

extension MessageStore {
    /// - Input: exact chat and visit at the original local read.
    /// - Output: connection/scene-feed evidence, or nil if the source is unknown.
    /// - What: captures only scalar identity; never reads rows or changes history.
    /// - Dependencies: the bound local DatabaseBridge and its prepared generation.
    func capturePassiveLocalHistoryCompletion(sessionID: String, visitID: UUID) -> PassiveLocalHistoryCompletion? {
        guard !Task.isCancelled, !sessionID.isEmpty, visitID == partsHydrationVisitID,
              currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              let bridge = dbBridge as? DatabaseBridge, let generation = bridge.db.startupReadReceipt else { return nil }
        // Dictionary keys use canonical Swift equality; the stored feed key must be byte-exact.
        if let index = feeds.index(forKey: sessionID),
           !feeds[index].key.utf8.elementsEqual(sessionID.utf8) { return nil }
        return .init(session: Data(sessionID.utf8), bridge: ObjectIdentifier(bridge), generation: generation,
                     readVisit: visitID, openingID: openingHistoryID)
    }

    /// - Input: an already selected scene feed's current exact chat and visit.
    /// - Output: true only if its own retained local read completed on this generation.
    /// - What: returning to cached A cannot borrow B's active loadedSessionID,
    ///   and an old visit, dropped/rebuilt feed or disconnected database fails closed.
    /// - Dependencies: current selection, feed completion and bridge generation.
    package func hasCompletedPassiveLocalHistory(sessionID: String, visitID: UUID) -> Bool {
        guard visitID == partsHydrationVisitID, !isLoadingMessages,
              currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              let index = feeds.index(forKey: sessionID), feeds[index].key.utf8.elementsEqual(sessionID.utf8)
        else { return false }
        let feed = feeds[index].value
        guard let completed = feed.passiveLocalHistoryCompletion,
              !feed.messages.isEmpty, feed.windowStart != nil,
              completed.session == Data(sessionID.utf8),
              let bridge = dbBridge as? DatabaseBridge, ObjectIdentifier(bridge) == completed.bridge,
              bridge.db.startupReadReceipt == completed.generation else { return false }
        return true
    }

    /// Read-only passive prerequisite: the existing local navigator must have
    /// finished its own generic source publication before a new source proof
    /// can be requested. This flag never suppresses that publisher.
    package var passiveLocalNavigatorReady: Bool {
        feeds[visibleKey]?.navigatorPresentation == .complete && openingNavigatorRead == nil
    }
}
