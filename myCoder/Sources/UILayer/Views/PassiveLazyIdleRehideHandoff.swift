import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Independent of the deadline reducer: publication itself invalidates that
/// reducer's old stamp. This exact, temporary native transaction may complete
/// only for its own previously acknowledged body. It never releases caches.
@MainActor
struct PassiveLazyIdleRehideHandoff {
    let verified: PassiveLazyIdleDeadlineState.Verified
    let reservationID: UUID
    let old: PassiveLazyPrependRuntime.Publication
    let previous: PassiveChatPresentationWindow
    let target: PassiveChatPresentationWindow

    let firstVisible: PassiveLazyNativeRowSample
    let interactionID: UUID

    var sourceIsCurrent: Bool { verified.sourceIsCurrent }

    var removedIDs: [String] {
        guard target.presentedIDs.count < old.displayedIDs.count else { return [] }
        return Array(old.displayedIDs.prefix(old.displayedIDs.count - target.presentedIDs.count))
    }

    /// - Input: actual still-published old body and its current native receipt.
    /// - Output: true only before the first new body on the same unmoved viewport.
    /// - What: the expired ticket cannot borrow a successor's publication, write stamp
    ///   or away-and-return epoch. No scrolling or storage mutation.
    /// - Dependencies: original native observation and exact local registry/ledger.
    func admitsOld(publication: PassiveLazyPrependRuntime.Publication, native: PassiveLazyPrependRuntime,
                   ledger: PassiveChatRemountLedger) -> Bool {
        guard publication == old, sourceIsCurrent,
              native.registry.visibleAnchor(stamp: old.stamp, ledger: ledger) == firstVisible,
              let viewport = native.registry.observedViewportReceipt(stamp: old.stamp,
                   presentedIDs: old.displayedIDs, ledger: ledger),
              let scroll = ledger.currentLazyNativeScroll(lease: viewport.lease),
              ledger.currentMapping(lease: viewport.lease) == viewport.mapping else { return false }
        return viewport == verified.armed.request.observation.viewport
            && viewport.isAtPhysicalBottom && viewport.isScrollable
            && native.registry.ownedText.permitsIdleRemoval(old: old, retainedIDs: target.presentedIDs, scroll: scroll)
    }

    /// - Input: proposed native publication after the old reservation was issued.
    /// - Output: true only for its exact target revision and retained suffix.
    /// - What: source/raw keys are unchanged; no newer display/owner is accepted.
    /// - Dependencies: byte-exact native publication identities.
    func matchesNew(_ publication: PassiveLazyPrependRuntime.Publication) -> Bool {
        publication.scope == old.scope && publication.stamp.sourceRevision == old.stamp.sourceRevision
            && publication.stamp != old.stamp && publication.structuralRevision == target.revision
            && PassiveLazyStructuralPanelRuntime.exact(publication.rawIDs, old.rawIDs)
            && PassiveLazyStructuralPanelRuntime.exact(publication.displayedIDs, target.presentedIDs)
    }

    /// - Input: freshly revalidated full-span proof and original expired claim.
    /// - Output: a narrower typed suffix only for completely authorized groups.
    /// - What: native marker absence is not visibility proof; retained viewport
    ///   coverage/lead-ins are separately mandatory at reservation and publication.
    /// - Dependencies: matched canonical storage capture and typed group boundary.
    static func candidate(canonical: ChatFeedSnapshot, evidence: PassiveChatPresentationWindow.Evidence,
                          previous: PassiveChatPresentationWindow, baseline: PassiveChatPresentationWindow,
                          verified: PassiveLazyIdleDeadlineState.Verified,
                          current: PassiveLazyIdleEncounterTracker.Observation) -> PassiveChatPresentationWindow? {
        let requested = verified.armed.request.observation
        guard current == requested, current.mayCheckDeadline, !verified.groups.isEmpty,
              verified.groups.isSubset(of: current.eligibleGroups.intersection(current.encounteredGroups)),
              previous.revision == current.publication.presentationRevision,
              previous.owner == current.visit.display.owner,
              previous.owner.chatID.utf8.elementsEqual(current.visit.display.owner.chatID.utf8),
              !current.viewport.observedVisibleIDs.isEmpty,
              PassiveLazyStructuralPanelRuntime.exact(previous.presentedIDs, current.publication.presentedIDs),
              PassiveLazyStructuralPanelRuntime.exact(previous.canonicalIDs, baseline.canonicalIDs),
              baseline.owner == previous.owner,
              baseline.owner.chatID.utf8.elementsEqual(previous.owner.chatID.utf8),
              let next = previous.idleRehideCandidate(canonical: canonical, evidence: evidence,
                  baselineHiddenIDs: Array(baseline.canonicalIDs.prefix(baseline.hiddenPrefixCount)),
                  authorizedGroupIDs: verified.groups),
              next.hiddenPrefixCount <= baseline.hiddenPrefixCount,
              current.viewport.observedVisibleIDs.isSubset(of: Set(next.presentedIDs.map { Data($0.utf8) }))
              else { return nil }
        return next
    }
}

extension PassiveLazyStructuralPanelRuntime {
    /// - Input: exact consumed idle deadline and newly validated narrower display window.
    /// - Output: one native reservation, retaining the former acknowledged suffix until publication.
    /// - What: no evictions; active data and legacy scroll correction remain untouched.
    /// - Dependencies: current verified claim, same source and native bottom/lead-in check.
    func beginIdleRehide(target: PassiveChatPresentationWindow, verified: PassiveLazyIdleDeadlineState.Verified,
                         native: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger) -> UUID? {
        guard hasRevealedIdleRows, idleRehide == nil, trimID == nil, let previous = window,
              let old = acknowledged, desired == old, let baseline = candidate?.window,
              target.hiddenPrefixCount <= baseline.hiddenPrefixCount,
              idleDeadline.verified?.armed.ticket == verified.armed.ticket,
              idleObservation.current == verified.armed.request.observation,
              verified.sourceIsCurrent, idleDeadline.verified?.groups == verified.groups,
              let firstVisible = native.registry.visibleAnchor(stamp: old.stamp, ledger: ledger),
              let scroll = ledger.currentLazyNativeScroll(lease: firstVisible.lease),
              ledger.currentMapping(lease: firstVisible.lease) == firstVisible.mapping,
              native.registry.ownedText.permitsIdleRemoval(old: old, retainedIDs: target.presentedIDs, scroll: scroll),
              let id = trim.armIdleRehide(currentWindow: previous, candidate: target, old: old,
                                           registry: native.registry, ledger: ledger) else { return nil }
        let handoff = PassiveLazyIdleRehideHandoff(verified: verified, reservationID: id, old: old,
                                                 previous: previous, target: target, firstVisible: firstVisible,
                                                 interactionID: idleReleaseInteractionID)
        guard handoff.admitsOld(publication: old, native: native, ledger: ledger) else {
            trim.cancel(id: id)
            return nil
        }
        clearObservation(native: native)
        idleDeadline.invalidate()
        window = target
        trimID = id
        trimIssued = false
        idleRehide = handoff
        return id
    }

    /// - Input: local veto while the old broader body still owns the viewport.
    /// - Output: the same already acknowledged suffix, not a speculative rebuild.
    /// - What: restore only an unissued proposal; once issued use the generic
    ///   fail-open path, without corrective native scroll.
    /// - Dependencies: exact old acknowledgement and matching pending trim.
    func cancelUnissuedIdleRehide(native: PassiveLazyPrependRuntime) -> Bool {
        guard let idleRehide, trimID == idleRehide.reservationID, !trimIssued,
              desired == idleRehide.old, acknowledged == idleRehide.old else { return false }
        trim.cancel(id: idleRehide.reservationID)
        clearObservation(native: native)
        timeout?.cancel()
        timeout = nil
        self.idleRehide = nil
        trimID = nil
        window = idleRehide.previous
        idleDeadline.invalidate()
        return true
    }
}

extension PassiveLazyStructuralPanelRuntime {
    /// - Input: issued reservation and actual replacement body in the same scene.
    /// - Output: one receipt for exactly the removed prefix after a stable native mount.
    /// - What: wait for positive coverage of all previously visible rows. No scroll
    ///   correction or cache work is permitted while the new geometry is uncertain.
    /// - Dependencies: the current local viewport, exact old anchor and storage epoch.
    func acknowledgeIdleRehide(_ handoff: PassiveLazyIdleRehideHandoff, publication: Publication,
                               native: PassiveLazyPrependRuntime,
                               ledger: PassiveChatRemountLedger) -> PassiveLazyResidentTailTrim.Outcome {
        let armed = handoff.verified.armed
        let previous = armed.request.observation.viewport
        guard let candidate, handoff.reservationID == trimID, handoff.interactionID == idleReleaseInteractionID,
              acknowledged == handoff.old, handoff.matchesNew(publication), handoff.sourceIsCurrent,
              native.registry.stamp == publication.stamp, ledger.activeLease == previous.lease,
              ledger.currentMapping(lease: previous.lease) == previous.mapping else { return .rejected }
        guard let viewport = native.registry.observedViewportReceipt(stamp: publication.stamp,
                  presentedIDs: publication.displayedIDs, ledger: ledger),
              let first = native.registry.visibleAnchor(stamp: publication.stamp, ledger: ledger),
              previous.observedVisibleIDs.isSubset(of: viewport.observedVisibleIDs) else { return .awaitingMarker }
        guard viewport.lease == previous.lease, viewport.mapping == previous.mapping,
              viewport.observedVisibleIDs == previous.observedVisibleIDs, viewport.isAtPhysicalBottom,
              viewport.isScrollable, first.rowID.utf8.elementsEqual(handoff.firstVisible.rowID.utf8),
              first.scale == handoff.firstVisible.scale, first.viewportHeight == handoff.firstVisible.viewportHeight,
              first.rowHeight == handoff.firstVisible.rowHeight,
              abs(first.viewportY - handoff.firstVisible.viewportY) < 1 / first.scale else { return .rejected }
        let (result, receipt) = trim.acknowledgeIdleRehide(id: handoff.reservationID, new: publication,
                                                          registry: native.registry, ledger: ledger)
        guard result == .confirmed else { return result }
        guard let receipt, let ids = receipt.exactHiddenIDs(current: publication, registry: native.registry, ledger: ledger),
              !ids.isEmpty, Self.exact(ids, handoff.removedIDs) else { return .rejected }
        acknowledgedIdleRelease = .init(acknowledgement: receipt, publication: publication,
            source: armed.request.source, opening: armed.opening, scope: armed.request.scope,
            removedIDs: ids, baselineHiddenRawIDs: candidate.hiddenRawIDs,
            interactionID: idleReleaseInteractionID, viewport: viewport)
        return .confirmed
    }

    /// - Input: one native acknowledgement from this scene.
    /// - Output: at most one derivative-release receipt.
    /// - What: transfer the receipt only after the shortened publication was accepted.
    /// - Dependencies: exact current acknowledged and desired body.
    func takeAcknowledgedIdleRelease() -> PassiveLazyIdleDerivativeRelease? {
        defer { acknowledgedIdleRelease = nil }
        guard let receipt = acknowledgedIdleRelease, receipt.publication == acknowledged,
              desired == acknowledged, !isTransitionPending,
              receipt.interactionID == idleReleaseInteractionID else { return nil }
        return receipt
    }

    /// - Input: a reader interaction, a different publication or a discarded visit.
    /// - Output: no pending callbacks or retained receipt for the old scene state.
    /// - What: delayed native returns cannot inherit another interaction's authority.
    /// - Dependencies: local return subscription and interaction identity.
    func revokeIdleRelease() {
        idleReleaseInteractionID = UUID()
        acknowledgedIdleRelease = nil
        idleReturnSubscription.cancel()
    }
}
