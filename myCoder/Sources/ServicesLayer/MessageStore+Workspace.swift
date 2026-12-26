import MyCoderCore

extension MessageStore {
    /// - Input: chat whose work finished in another window of this database.
    /// - Output: none.
    /// - What: re-read a visible local tail or discard only a stale inactive
    ///   feed. Never clear a live response, unsaved work, or a historical page.
    /// - Dependencies: protectedHistoryIDs, loadFromDatabase.
    @MainActor
    package func reconcileWorkspaceTurn(sessionID: String) {
        guard let feed = feeds[sessionID], !feed.hasNewerMessages,
              protectedHistoryIDs(sessionID: sessionID).isEmpty,
              historyTurnPhases?.phase(for: sessionID)?.isActive != true else { return }
        guard currentSessionID == sessionID else {
            feeds[sessionID] = nil
            return
        }
        loadFromDatabase(sessionId: sessionID, limit: ChatWindowLogic.initialTail, deferNavigator: true)
    }
}
