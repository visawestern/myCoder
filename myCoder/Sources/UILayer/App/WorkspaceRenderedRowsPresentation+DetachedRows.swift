import MyCoderCore
import MyCoderServices

extension WorkspaceRenderedRowsPresentation {
    /// - Input: actual removed native receipts, and the already revalidated eager idle display/lease/pool.
    /// - Output: count of removed reconstructible rows belonging to this scene.
    /// - What: accepts only this scene's exact live-lease receipts; no inferred,
    ///   mounted, never-returned or foreign row. Duplicate layouts count once.
    /// - Dependencies: RenderedTextViewPool.DetachedRowRelease, RenderedMessageStore.
    @discardableResult
    package func releaseDetachedRows(_ detached: RenderedTextViewPool.DetachedRowRelease,
                                     expectedOwner: ChatTurnDisplayPolicy.Owner, pool: RenderedTextViewPool,
                                     authorization: PassiveTextPoolSceneReturnAuthorization) -> Int {
        guard ownerID == expectedOwner.windowID, !expectedOwner.chatID.isEmpty,
              let rows = detached.claimScopedRows(for: pool, display: expectedOwner,
                                                  authorization: authorization) else { return 0 }
        let ids = Set(rows.map { RenderedCacheID($0.messageID) })
        return store.removeReconstructibleRows(sessionID: expectedOwner.chatID, messageIDs: ids)
    }
}
