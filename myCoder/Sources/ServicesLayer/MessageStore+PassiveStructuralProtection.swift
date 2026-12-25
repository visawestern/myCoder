import Foundation

extension MessageStore {
    /// - Input: the currently displayed chat and its exact hydration visit.
    /// - Output: existing protected history IDs, or nil for another visit.
    /// - What: passive UI admission reads the same live/unsaved protection
    ///   without modifying operational state or canonical history.
    /// - Dependencies: protectedHistoryIDs.
    @MainActor
    package func passiveStructuralProtectedHistoryIDs(sessionID: String, visitID: UUID) -> Set<String>? {
        guard currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              partsHydrationVisitID == visitID else { return nil }
        return protectedHistoryIDs(sessionID: sessionID)
    }
}
