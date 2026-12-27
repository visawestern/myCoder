import AppKit
import Foundation
import MyCoderServices
import MyCoderStorage

extension PassiveLazyStructuralPanelRuntime {
    /// - Input: actual acknowledged shortened body and explicit older resident request.
    /// - Output: pending exact same-source whole-group reveal or nil; no canonical data operation.
    /// - What: previous accepted window remains recoverable only until first new body is issued.
    /// - Dependencies: native visible anchor, typed window commit and current publication.
    package func beginReveal(native: PassiveLazyPrependRuntime,
                             onCompletion: @escaping @MainActor (UUID, Bool) -> Void) -> Bool {
        guard let previous = window, previous.hasHiddenCanonicalRows, !isTransitionPending,
              acknowledged != nil, acknowledged == desired,
              let next = native.beginResidentReveal(window: previous, onCompletion: onCompletion) else { return false }
        revokeIdleRelease()
        idleObservation.clearCurrent()
        idleDeadline.invalidate()
        clearObservation(native: native)
        previousRevealWindow = previous
        window = next.window
        reveal = next
        revealIssued = false
        revealCorrectionCancelled = false
        return true
    }

    /// - Input: a vetoed reveal before any new body was issued.
    /// - Output: previous still-acknowledged local window retained, or false for fail-open.
    /// - What: never re-hide published data. Real input cannot provoke a new prepend.
    /// - Dependencies: same old acknowledged publication and exact typed request.
    package func cancelUnissuedReveal(native: PassiveLazyPrependRuntime) -> Bool {
        guard let reveal, !revealIssued, let previous = previousRevealWindow,
              let acknowledged, desired == acknowledged, acknowledged.structuralRevision == previous.revision,
              acknowledged.stamp.sourceRevision == candidate?.sourceRevision,
              Self.exact(previous.presentedIDs, acknowledged.displayedIDs) else { return false }
        native.cancelResidentReveal(requestID: reveal.requestID)
        self.reveal = nil
        revealIssued = false
        revealCorrectionCancelled = false
        previousRevealWindow = nil
        window = previous
        return true
    }

    /// - Input: exact native terminal reveal callback and current recorded publication.
    /// - Output: true only for accepted real reading-anchor acknowledgement.
    /// - What: a stale callback cannot overwrite the old or a later window.
    /// - Dependencies: exact request, owner/source and structural revision.
    package func finishReveal(id: UUID, accepted: Bool) -> Bool {
        guard let reveal, reveal.requestID == id, accepted, revealIssued, !revealCorrectionCancelled, let publication = desired,
              publication.structuralRevision == reveal.window.revision else { return false }
        acknowledged = publication
        self.reveal = nil
        revealIssued = false
        revealCorrectionCancelled = false
        previousRevealWindow = nil
        return true
    }

    /// - Input: actual already issued wider same-source resident reveal.
    /// - Output: retain its prospective body while revoking native correction.
    /// - What: never restore a shorter body or expand to raw canonical on a
    ///   reader's new input; no old anchor-preserved claim is made.
    /// - Dependencies: original acknowledged scope and exact issued revision.
    func retainIssuedRevealWithoutCorrection(native: PassiveLazyPrependRuntime) -> Bool {
        guard let reveal, revealIssued, let previous = previousRevealWindow,
              let acknowledged, let candidate, let window, window.revision == reveal.window.revision,
              acknowledged.structuralRevision == previous.revision, acknowledged.scope == candidate.scope,
              acknowledged.stamp.sourceRevision == candidate.sourceRevision,
              Self.exact(acknowledged.rawIDs, candidate.rawIDs),
              Self.exact(window.presentedIDs, reveal.window.presentedIDs) else { return false }
        if !revealCorrectionCancelled {
            revealCorrectionCancelled = true
            native.cancelResidentReveal(requestID: reveal.requestID)
            clearObservation(native: native)
            idleObservation.clearCurrent()
            idleDeadline.invalidate()
        }
        return true
    }

    /// - Input: the actual new widened publication and a fresh local marker.
    /// - Output: acknowledge its displayed membership, not its canceled old anchor.
    /// - What: no scroll command. Until positive native proof the wider body
    ///   remains inert for further reveal or idle; no speculative rollback.
    /// - Dependencies: exact source, current native owner and positive membership.
    func acknowledgeRetainedReveal(publication: Publication, native: PassiveLazyPrependRuntime,
                                   ledger: PassiveChatRemountLedger) -> Bool {
        guard revealCorrectionCancelled, revealIssued, let reveal, let previous = acknowledged,
              let candidate, let window, desired == publication, native.scope == publication.scope,
              publication.scope == previous.scope, publication.scope == candidate.scope,
              publication.stamp.sourceRevision == candidate.sourceRevision,
              let bridge = candidate.bridge, bridge.db.startupReadReceipt == candidate.generation,
              publication.stamp.owner == candidate.scope.owner,
              publication.stamp.owner.chatID.utf8.elementsEqual(candidate.scope.owner.chatID.utf8),
              publication.stamp.projectRoot.utf8.elementsEqual(candidate.scope.projectRoot.utf8),
              publication.stamp.hydrationVisitID == candidate.scope.hydrationVisitID,
              publication.stamp != previous.stamp, publication.structuralRevision == reveal.window.revision,
              window.revision == reveal.window.revision,
              Self.exact(publication.rawIDs, candidate.rawIDs),
              Self.exact(publication.displayedIDs, window.presentedIDs),
              publication.displayedIDs.count > previous.displayedIDs.count,
              Self.exact(previous.displayedIDs, Array(publication.displayedIDs.suffix(previous.displayedIDs.count))),
              let current = native.registry.visibleAnchor(stamp: publication.stamp, ledger: ledger),
              publication.displayedIDs.contains(where: { $0.utf8.elementsEqual(current.rowID.utf8) }),
              let scope = current.lease.scope, scope.sceneID == candidate.scope.owner.windowID,
              scope.chatID.utf8.elementsEqual(candidate.scope.owner.chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(candidate.scope.projectRoot.utf8) else { return false }
        let added = publication.displayedIDs.prefix(publication.displayedIDs.count - previous.displayedIDs.count)
        let addedIsVisible = added.contains(where: { $0.utf8.elementsEqual(current.rowID.utf8) })
        if current.hasSameAttachment(as: reveal.originalAnchor) {
            guard current.maxOffsetY - reveal.originalAnchor.maxOffsetY >= 1 / current.scale
                || addedIsVisible else { return false }
        } else {
            guard addedIsVisible else { return false }
            // A resized/remounted local document cannot compare geometry with
            // the old reading anchor. Admit its fresh exact body membership
            // only; no earlier encounter, deadline, return receipt or settle
            // task from the old attachment may survive.
            idleObservation.invalidate()
            idleDeadline.invalidate()
            revokeIdleRelease()
            settleTask?.cancel()
            settleTask = nil
        }
        acknowledged = publication
        self.reveal = nil
        revealIssued = false
        revealCorrectionCancelled = false
        previousRevealWindow = nil
        clearObservation(native: native)
        return true
    }
}
