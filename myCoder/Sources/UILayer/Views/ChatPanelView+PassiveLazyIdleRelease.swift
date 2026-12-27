import Foundation
import MyCoderStorage
import MyCoderServices

extension ChatPanelView {
    /// - Input: one real acknowledged idle re-hide from the current lazy coordinator.
    /// - Output: one exact initial release and a bounded callback for actual later returns.
    /// - What: register before release, never poll. A late SwiftUI dismantle
    ///   can trigger only its own hidden row and current native/source proof.
    /// - Dependencies: once-transferred native acknowledgement and exact scene.
    func releaseAcknowledgedLazyIdleRows() {
        let runtime = passiveLazyStructural
        guard let release = runtime.takeAcknowledgedIdleRelease(),
              let pool = passiveStructuralUIServices?.textViewPool,
              let authorization = passiveStructuralPoolAuthorization else { return }
        let owner = release.publication.scope.owner
        runtime.idleReturnSubscription.cancel()
        guard let id = pool.observeScopedDetachedReturns(display: owner, authorizedMessageIDs: Set(release.removedIDs),
            authorization: authorization, expiresAt: release.expiresAt, onReturn: { receipt in
                if releaseDetachedLazyIdleRowsIfCurrent(release, triggeredRowID: receipt.messageID) == nil {
                    runtime.idleReturnSubscription.cancel()
                }
            }) else { return }
        runtime.idleReturnSubscription.install(pool: pool, ownerID: owner.windowID, observationID: id)
        if releaseDetachedLazyIdleRowsIfCurrent(release) == nil { runtime.idleReturnSubscription.cancel() }
    }

    /// - Input: captured actual native idle acknowledgement and the currently mounted scene.
    /// - Output: count of proven detached native and reconstructible row removals.
    /// - What: independently recheck live bound source, owner/DB, full raw
    ///   presentation, protections and pool identity on every attempt.
    /// - Dependencies: same ordinary passive structural candidate and scoped cache.
    private func releaseDetachedLazyIdleRowsIfCurrent(_ release: PassiveLazyIdleDerivativeRelease,
                                                      triggeredRowID: String? = nil)
        -> PassiveLazyIdleDerivativeRelease.Counts? {
        let runtime = passiveLazyStructural
        guard lazyStructuralStillCurrent(), !runtime.isTransitionPending, runtime.navigation == nil,
              !appState.isLoading, let window = runtime.window, let current = runtime.acknowledged,
              runtime.desired == current, current == release.publication,
              let candidate = runtime.candidate, let bridge = candidate.bridge,
              appState.databaseBridge === bridge, messageStore.dbBridge === bridge,
              bridge.db.startupReadReceipt == candidate.generation,
              let selected = appState.selectedSession,
              let workspace = appState.selectedWorkspace,
              passiveScrollSceneID == current.scope.owner.windowID,
              let source = workspacePassiveVisualHistory?.source(sceneID: current.scope.owner.windowID, bridge: bridge),
              source === release.source,
              let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: current.scope.owner.chatID, visitID: current.scope.hydrationVisitID),
              let pool = passiveStructuralUIServices?.textViewPool,
              let authorization = passiveStructuralPoolAuthorization,
              let scene = workspaceRenderedRows, messageStore.renderedRows === scene.store else { return nil }
        let scope = PassiveVisualHistoryScope(owner: current.scope.owner, projectRoot: workspace.path,
            sessionDirectory: selected.directory, hydrationVisitID: current.scope.hydrationVisitID,
            sourceRevision: current.stamp.sourceRevision)
        guard scope == release.scope,
              PassiveLazyStructuralPanelRuntime.exact(candidate.hiddenRawIDs, release.baselineHiddenRawIDs) else { return nil }
        let result = release.release(current: current, window: window, currentInteractionID: runtime.idleReleaseInteractionID,
            protectedRawIDs: rawProtection, native: passiveLazyPrepend, ledger: passiveScrollRemountLedger,
            pool: pool, authorization: authorization, scene: scene, triggeredRowID: triggeredRowID)
        #if DEBUG
        passiveLazyPrepend.registry.ownedText.evidence?.finish(release, counts: result)
        #endif
        return result
    }
}
