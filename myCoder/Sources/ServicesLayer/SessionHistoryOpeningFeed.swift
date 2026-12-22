import Foundation

/// Mutable feed state owned by one visible chat panel.
@MainActor
package protocol SessionHistoryOpeningFeed: AnyObject {
    var currentSessionID: String? { get set }
    var hasOpeningHistoryRows: Bool { get }
    var openingHistoryID: UUID? { get set }
    var loadingSessionID: String? { get set }

    /// - Input: none.
    /// - Output: the previous async read no longer owns the opening.
    /// - What: cancels its task and clears its loading marker if present.
    /// - Dependencies: the current opening and its task.
    func cancelOpeningHistory()

    /// - Input: none.
    /// - Output: no chat is currently displayed; per-chat feeds remain.
    /// - What: releases the visible association without discarding messages.
    /// - Dependencies: the current visible feed.
    func detach()
}

extension SessionHistoryOpeningFeed {
    /// - Input: the new chat and a reset for its panel-local presentation.
    /// - Output: a fresh opening ID, published before the history reader starts.
    /// - What: cancels the previous read; preserves a populated same-chat feed,
    ///   otherwise detaches, binds the selected chat and resets row state.
    /// - Dependencies: session ownership, visible rows and the prior opening.
    package func beginOpeningHistory(sessionID: String, resetPresentation: () -> Void) -> UUID {
        cancelOpeningHistory()
        if currentSessionID != sessionID || !hasOpeningHistoryRows {
            detach()
            currentSessionID = sessionID
            resetPresentation()
        }
        let openingID = UUID()
        openingHistoryID = openingID
        loadingSessionID = sessionID
        return openingID
    }
}
