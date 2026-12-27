import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// One acknowledged lazy re-hide's derivative-release receipt. It holds no
/// native view, raw message or active store handle. The native acknowledgement
/// can still reject a moved/remounted viewport or expired reservation.
@MainActor
struct PassiveLazyIdleDerivativeRelease {
    let acknowledgement: PassiveLazyResidentTailTrim.IdleRehideAcknowledgement
    let publication: PassiveLazyPrependRuntime.Publication
    let source: PassiveVisualHistorySource
    let opening: PassiveVisualHistorySource.Opening
    let scope: PassiveVisualHistoryScope
    let removedIDs: [String]
    let baselineHiddenRawIDs: [String]
    let interactionID: UUID
    let viewport: PassiveLazyViewportReceipt
    var expiresAt: ContinuousClock.Instant { acknowledgement.expiresAt }

    private var sourceIsCurrent: Bool {
        do { return try source.isCurrent(opening: opening, currentScope: scope) }
        catch { return false }
    }

    struct Counts: Equatable {
        let nativeViews: Int
        let derivedRows: Int
    }

    /// - Input: actual acknowledged body, current protected raw IDs, source,
    ///   native viewport and live scene pool/derived-cache owner.
    /// - Output: only actual detached native/derived removals or nil if stale.
    /// - What: retire only the hidden shell’s own child after a native ack.
    ///   The pool verifies physical detach and the same lease before issuing
    ///   a one-use receipt. Canonical messages and SQL remain untouched.
    /// - Dependencies: original native ack, same DB/write epoch and scoped pool.
    func release(current: PassiveLazyPrependRuntime.Publication, window: PassiveChatPresentationWindow,
                 currentInteractionID: UUID, protectedRawIDs: Set<String>, native: PassiveLazyPrependRuntime,
                 ledger: PassiveChatRemountLedger, pool: RenderedTextViewPool,
                 authorization: PassiveTextPoolSceneReturnAuthorization,
                 scene: WorkspaceRenderedRowsPresentation, triggeredRowID: String? = nil) -> Counts? {
        let owner = publication.scope.owner
        let protected = Set(protectedRawIDs.map { Data($0.utf8) })
        let raw = Set(publication.rawIDs.map { Data($0.utf8) })
        let baseline = Set(baselineHiddenRawIDs.map { Data($0.utf8) })
        let hidden = Set(window.canonicalIDs.prefix(window.hiddenPrefixCount).map { Data($0.utf8) })
        let removed = Set(removedIDs.map { Data($0.utf8) })
        guard current == publication, window.owner == owner,
              window.owner.chatID.utf8.elementsEqual(owner.chatID.utf8),
              window.revision == publication.structuralRevision,
              currentInteractionID == interactionID, scope.owner == owner,
              scope.owner.chatID.utf8.elementsEqual(owner.chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(publication.scope.projectRoot.utf8),
              scope.sourceRevision == publication.stamp.sourceRevision,
              scope.hydrationVisitID == publication.scope.hydrationVisitID,
              !removed.isEmpty, removed.count == removedIDs.count,
              protected.isSubset(of: raw), baseline.isSubset(of: raw), protected.isDisjoint(with: baseline),
              removed.isSubset(of: hidden), removed.isSubset(of: baseline), removed.isDisjoint(with: protected),
              PassiveLazyStructuralPanelRuntime.exact(window.presentedIDs, current.displayedIDs),
              authorization.ownerID == owner.windowID, authorization.isAuthorized(for: pool),
              scene.ownerID == owner.windowID,
              source.sceneID == owner.windowID, opening.scope == scope,
              sourceIsCurrent,
              let visible = native.registry.observedViewportReceipt(stamp: current.stamp,
                  presentedIDs: current.displayedIDs, ledger: ledger),
              visible == viewport, visible.isAtPhysicalBottom, visible.isScrollable,
              visible.observedVisibleIDs.isDisjoint(with: removed),
              let nativeHiddenIDs = acknowledgement.exactHiddenIDs(current: current,
                registry: native.registry, ledger: ledger),
              PassiveLazyStructuralPanelRuntime.exact(nativeHiddenIDs, removedIDs) else { return nil }
        let selected: Set<String>
        if let triggeredRowID {
            guard nativeHiddenIDs.contains(where: { $0.utf8.elementsEqual(triggeredRowID.utf8) }) else { return nil }
            selected = [triggeredRowID]
        } else {
            selected = Set(nativeHiddenIDs)
            _ = native.registry.ownedText.retireAcknowledged(acknowledgement: acknowledgement,
                new: current, removedIDs: removedIDs, viewport: viewport, native: native, ledger: ledger,
                stillCurrent: { authorization.isAuthorized(for: pool) && sourceIsCurrent })
            guard sourceIsCurrent,
                  native.registry.observedViewportReceipt(stamp: current.stamp, presentedIDs: current.displayedIDs,
                                                         ledger: ledger) == viewport,
                  let stillHidden = acknowledgement.exactHiddenIDs(current: current, registry: native.registry, ledger: ledger),
                  PassiveLazyStructuralPanelRuntime.exact(stillHidden, removedIDs) else { return nil }
        }
        let detached = pool.releaseDetachedRows(display: owner, authorizedMessageIDs: selected,
            returnedAtOrBefore: ContinuousClock.now, authorization: authorization, requireMatchingSceneLease: true,
            requireRepresentableReturn: true)
        let derived = scene.releaseDetachedRows(detached, expectedOwner: owner, pool: pool, authorization: authorization,
                                                 requireNoLiveTextSibling: true)
        return .init(nativeViews: detached.releasedViewCount, derivedRows: derived)
    }
}
