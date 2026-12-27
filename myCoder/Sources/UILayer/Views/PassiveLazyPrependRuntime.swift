import Foundation
import SwiftUI
import MyCoderServices

/// One local lazy feed's optional direct-page correction. It owns only bounded
/// row identities and native scalar receipts; no canonical payload or global bridge.
@MainActor
package final class PassiveLazyPrependRuntime {
    package typealias Scope = PassiveOrdinaryPrependRuntime.Geometry.Scope

    private struct ResidentExpectation {
        let revision: UUID
        let displayedIDs: [String]
        let onCompletion: @MainActor (UUID, Bool) -> Void
        var mayPublish = false
    }

    private struct Page {
        let id: UUID
        let old: Publication
        let anchor: PassiveLazyNativeRowSample
        let origin: PassiveLazyPrependScrollOrigin
        var armed = false
        var sourceRevision: UUID?
        var publication: Publication?
        var proxyIssued = false
        var deadline: ContinuousClock.Instant?
        var resident: ResidentExpectation?
    }

    package let registry = PassiveLazyRowRegistry()
    private(set) package var scope: Scope?
    private var desired: Publication?
    private lazy var directHandle = PassiveChatScrollHandle.directFixture()
    private var scrollHandle: PassiveChatScrollHandle?
    private var page: Page?
    // A canceled direct invocation keeps only its UUID until its own completion.
    // Its later exact hook can decline stock compensation without any scroll authority.
    private var revokedRequestID: UUID?
    private weak var ledger: PassiveChatRemountLedger?
    private var expiry: Task<Void, Never>?
    private var residualScheduled = false
    private var observation: UUID?

    package init() {}

    package var hasPendingPage: Bool { page.map(isTimely) == true }

    /// - Input: actual immutable lazy canonical body and its exact local ledger.
    /// - Output: marker publication, or nil for unsupported/uncertain identity.
    /// - What: only one exact matched append-at-front source can retain a reservation.
    /// - Dependencies: current scope, ordered raw/display IDs, old native sample.
    package func stageBody(scope: Scope, sourceRevision: UUID, rawIDs: [String], displayedIDs: [String],
                           ledger: PassiveChatRemountLedger,
                           structuralWindow: PassiveChatPresentationWindow? = nil,
                           scrollHandle offered: PassiveChatScrollHandle? = nil) -> Publication? {
        let handle = offered ?? directHandle
        guard handle.isDirectFixture || handle.sceneID == scope.owner.windowID else {
            suspend()
            return nil
        }
        if self.scope != scope || self.ledger !== ledger || scrollHandle !== handle {
            suspend()
            self.scope = scope
            self.ledger = ledger
            scrollHandle = handle
        }
        guard Self.valid(rawIDs), Self.valid(displayedIDs), Self.ordered(displayedIDs, in: rawIDs) else {
            suspend()
            return nil
        }
        if let structuralWindow {
            guard structuralWindow.owner == scope.owner, Self.exactID(structuralWindow.owner.chatID, scope.owner.chatID),
                  Self.exact(structuralWindow.presentedIDs, displayedIDs),
                  Self.ordered(structuralWindow.canonicalIDs, in: rawIDs) else {
                revokePage()
                return nil
            }
        }
        let structuralRevision = structuralWindow?.revision
        if let desired, desired.stamp.sourceRevision == sourceRevision,
           desired.structuralRevision == structuralRevision,
           Self.exact(desired.rawIDs, rawIDs), Self.exact(desired.displayedIDs, displayedIDs) {
            return desired
        }
        let stamp = PassiveLazyPrependStamp(owner: scope.owner, projectRoot: scope.projectRoot,
            hydrationVisitID: scope.hydrationVisitID, sourceRevision: sourceRevision, revision: UUID())
        let publication = Publication(scope: scope, stamp: stamp, rawIDs: rawIDs, displayedIDs: displayedIDs,
                                      structuralRevision: structuralRevision)
        acceptNewPublication(publication, ledger: ledger)
        desired = publication
        registry.enter(stamp: stamp)
        registry.ownedText.record(publication)
        return publication
    }

    /// - Input: new lazy publication before its native views are updated.
    /// - Output: exact one-shot new page binding, otherwise canceled.
    /// - What: require old native position unchanged and both raw/display strict prepend.
    /// - Dependencies: page receipt, exact byte ordering, old local marker.
    private func acceptNewPublication(_ publication: Publication, ledger: PassiveChatRemountLedger) {
        guard var current = page else { return }
        let exactTransition: Bool
        if let resident = current.resident {
            exactTransition = resident.mayPublish && current.old.structuralRevision != nil
                && current.old.stamp.sourceRevision == publication.stamp.sourceRevision
                && Self.exact(current.old.rawIDs, publication.rawIDs)
                && publication.structuralRevision == resident.revision
                && Self.exact(resident.displayedIDs, publication.displayedIDs)
        } else {
            exactTransition = Self.isStrictPrepend(current.old.rawIDs, publication.rawIDs)
                && publication.structuralRevision == nil && current.old.structuralRevision == nil
        }
        guard current.armed, current.publication == nil, current.sourceRevision == publication.stamp.sourceRevision,
              current.old.scope == publication.scope, isTimely(current), current.origin.hasNoLiveStock(boundHandle: scrollHandle), exactTransition,
              Self.isStrictPrepend(current.old.displayedIDs, publication.displayedIDs),
              oldPositionStillCurrent(current, ledger: ledger) else {
            revokePage()
            return
        }
        current.publication = publication
        page = current
    }

    /// - Input: explicit local ordinary older-page invocation before async work.
    /// - Output: one opaque request ID, if an exact visible reading row exists.
    /// - What: no read/scroll; captures the current native anchor for later validation.
    /// - Dependencies: current marker publication and bounded native registry.
    package func beginPage() -> UUID? {
        if let page, !isTimely(page) { cancelPage() }
        guard page == nil, revokedRequestID == nil, let old = desired, old.structuralRevision == nil, let ledger,
              let anchor = registry.visibleAnchor(stamp: old.stamp, ledger: ledger),
              !anchor.isAtPhysicalBottom,
              old.displayedIDs.contains(where: { Self.exactID($0, anchor.rowID) }),
              let handle = scrollHandle,
              let origin = PassiveLazyPrependScrollOrigin(handle: handle, mapping: anchor.mapping) else { return nil }
        let id = UUID()
        page = Page(id: id, old: old, anchor: anchor, origin: origin)
        return id
    }

    /// - Input: exact direct-page request and expected pre-apply arm state.
    /// - Output: actual native ownership, not the older hook's stock-suppression bit.
    /// - What: a revoked or moved-by-one-pixel reservation cannot authorize canonical apply.
    /// - Dependencies: current local marker, same source and no competing stock anchor.
    package func hasExactDirectPage(_ id: UUID, armed: Bool) -> Bool {
        guard let current = page, current.id == id, current.resident == nil, current.armed == armed,
              current.publication == nil, current.sourceRevision == nil, desired == current.old,
              isTimely(current), let ledger, current.origin.hasNoLiveStock(boundHandle: scrollHandle) else { return false }
        return oldPositionStillCurrent(current, ledger: ledger)
    }

    /// - Input: actual currently published structural window and user request to reveal older resident turns.
    /// - Output: locally committed typed window and one native reservation; nil when uncertain.
    /// - What: use same raw/source and real visible away anchor; no ordinary page hook or DB read.
    /// - Dependencies: current native row registry, immutable window plan and exact local ledger.
    package func beginResidentReveal(window: PassiveChatPresentationWindow, count: Int = 1,
                                     onCompletion: @escaping @MainActor (UUID, Bool) -> Void) -> ResidentReveal? {
        if let page, !isTimely(page) { cancelPage() }
        guard page == nil, revokedRequestID == nil, let old = desired, let ledger, let handle = scrollHandle,
              !handle.hasLiveStockAnchor(),
              old.structuralRevision == window.revision, window.owner == old.scope.owner,
              Self.exactID(window.owner.chatID, old.scope.owner.chatID),
              Self.exact(window.presentedIDs, old.displayedIDs), Self.ordered(window.canonicalIDs, in: old.rawIDs),
              let anchor = registry.visibleAnchor(stamp: old.stamp, ledger: ledger), !anchor.isAtPhysicalBottom,
              let plan = window.planOlderTurns(owner: window.owner, revision: window.revision,
                                               preserving: anchor.rowID, count: count),
              plan.preserveVisibleAnchorID.map({ Self.exactID($0, anchor.rowID) }) == true,
              let origin = PassiveLazyPrependScrollOrigin(handle: handle, mapping: anchor.mapping) else { return nil }
        var next = window
        guard next.commit(plan), Self.isStrictPrepend(old.displayedIDs, next.presentedIDs),
              Self.exact(next.canonicalIDs, window.canonicalIDs) else { return nil }
        let id = UUID()
        var current = Page(id: id, old: old, anchor: anchor, origin: origin)
        current.armed = true
        current.sourceRevision = old.stamp.sourceRevision
        current.deadline = ContinuousClock.now + .milliseconds(650)
        current.resident = .init(revision: next.revision, displayedIDs: next.presentedIDs,
                                 onCompletion: onCompletion)
        page = current
        scheduleExpiry(id: id)
        return .init(requestID: id, window: next, originalAnchor: anchor)
    }

    /// - Input: actual first-body reservation and exact proposed typed resident window.
    /// - Output: one admission bit; stale input or source rejects without a native command.
    /// - What: re-read old physical position immediately before showing the resident prefix.
    /// - Dependencies: current owner, local marker and one typed committed plan.
    package func mayPublishResidentReveal(_ reveal: ResidentReveal) -> Bool {
        guard var current = page, current.id == reveal.requestID, var resident = current.resident else { return false }
        guard !resident.mayPublish, current.publication == nil, desired == current.old,
              resident.revision == reveal.window.revision,
              Self.exact(resident.displayedIDs, reveal.window.presentedIDs), isTimely(current), current.origin.hasNoLiveStock(boundHandle: scrollHandle),
              let ledger, oldPositionStillCurrent(current, ledger: ledger) else {
            revokePage()
            return false
        }
        resident.mayPublish = true
        current.resident = resident
        page = current
        return true
    }

    /// - Input: exact resident presentation request UUID. - Output: only its local cancellation.
    /// - What: no stale/cross-owner callback can revoke an unrelated ordinary page.
    /// - Dependencies: exact typed resident reservation.
    package func cancelResidentReveal(requestID: UUID) {
        guard let current = page, current.id == requestID, current.resident != nil else { return }
        cancelPage()
    }

    /// - Input: real existing will-prepend hook carrying its exact direct request UUID.
    /// - Output: true for the local reservation or exact revoked invocation; stock-free.
    /// - What: does not clear or modify any global bridge; the canonical page still applies.
    /// - Dependencies: unchanged local position, current owner and exact marker.
    package func armWillPrepend(requestID: UUID) -> Bool {
        if revokedRequestID == requestID { return true }
        guard var current = page, current.id == requestID, current.resident == nil, !current.armed else { return false }
        // Existing stock compensation is independent authority; don't combine
        // it with a new local command or disarm it from another panel.
        guard current.origin.hasNoLiveStock(boundHandle: scrollHandle) else {
            revokePage()
            return true
        }
        // A known direct page remains data-only after uncertainty/input.
        // Returning true prevents an unstable stock anchor on this invocation.
        guard desired == current.old, let ledger,
              registry.isAttached(sample: current.anchor, ledger: ledger),
              oldPositionStillCurrent(current, ledger: ledger) else {
            revokePage()
            return true
        }
        current.armed = true
        current.deadline = ContinuousClock.now + .milliseconds(650)
        page = current
        scheduleExpiry(id: current.id)
        return true
    }

    /// - Input: actual publisher's immutable current owner and previous/new source revisions.
    /// - Output: at most one attributed source transition; unrelated work cancels.
    /// - What: no data mutation or blanket disarm.
    /// - Dependencies: exact old publication and page identity.
    package func sourceChanged(baseScope: Scope, previousRevision: UUID, revision: UUID) {
        guard scope == baseScope else { return }
        guard var current = page, current.armed, isTimely(current), current.origin.isCurrent(boundHandle: scrollHandle),
              current.sourceRevision == nil, current.old.stamp.sourceRevision == previousRevision,
              previousRevision != revision else {
            revokePage()
            return
        }
        current.sourceRevision = revision
        page = current
    }

    /// - Input: completed existing page and its local request identity.
    /// - Output: clear the exact revoke token, or cancel a failed/unarmed exact request.
    /// - What: successful source/body events can finish the passive correction afterwards.
    /// - Dependencies: current page UUID.
    package func finishPage(requestID: UUID?, applied: Bool) {
        guard let requestID else { return }
        if revokedRequestID == requestID {
            revokedRequestID = nil
            return
        }
        guard let current = page, current.id == requestID, current.resident == nil else { return }
        if !applied || !current.armed { cancelPage() }
    }

    /// - Input: exact new actual body and its local nonanimated ScrollViewReader proxy.
    /// - Output: one immediate alignment command at most.
    /// - What: never a delayed retry or global bridge command; a missing tall row
    ///   may only receive the later exact native residual once it materializes.
    /// - Dependencies: new publication, exact retained attachment, old row geometry.
    package func issueProxy(for publication: Publication, proxy: (String, UnitPoint) -> Void) {
        guard var current = page, current.publication == publication,
              desired == publication, !current.proxyIssued, isTimely(current), current.origin.hasNoLiveStock(boundHandle: scrollHandle), let ledger,
              registry.isAttached(sample: current.anchor, ledger: ledger) else { return }
        let anchor = current.anchor
        let denominator = anchor.viewportHeight - anchor.rowHeight
        let unitY = abs(denominator) >= 1 / anchor.scale ? anchor.viewportY / denominator : 0
        guard unitY.isFinite else {
            cancelPage()
            return
        }
        current.proxyIssued = true
        page = current
        let requestID = current.id
        observation = registry.observe(stamp: publication.stamp, rowID: anchor.rowID) { [weak self] in
            self?.scheduleResidual(id: requestID)
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { proxy(anchor.rowID, UnitPoint(x: 0.5, y: unitY)) }
        scheduleResidual(id: current.id)
    }

    /// - Input: exact local user interaction (scroll/seek) optionally scoped by caller.
    /// - Output: cancels local page and observation only for the still-current scope.
    /// - What: no automatic correction may survive a real reader action.
    /// - Dependencies: exact local scope and current reservation.
    package func noteInteraction(expectedScope: Scope? = nil) {
        if let expectedScope, expectedScope != scope { return }
        revokePage()
    }

    /// - Input: disappearing branch's immutable actual scope.
    /// - Output: clears only its still-current visit; stale teardown is harmless.
    /// - What: no retained payload or globally shared scroller.
    /// - Dependencies: local scope equality.
    package func leave(expectedScope: Scope) {
        guard scope == expectedScope else { return }
        suspend()
    }

    /// - Input: current local branch becoming ineligible.
    /// - Output: clears local ownership, markers' observation and pending task.
    /// - What: cannot scroll or mutate unrelated displays.
    /// - Dependencies: exact local page cancellation.
    package func suspend() {
        revokePage()
        scope = nil
        desired = nil
        registry.enter(stamp: nil)
        registry.ownedText.record(nil)
        ledger = nil
        scrollHandle = nil
    }

    /// - Input: reserved old sample and still-mounted local ledger.
    /// - Output: whether old geometry has remained unchanged to one physical pixel.
    /// - What: any physical movement or missing/changed row revokes before publication.
    /// - Dependencies: exact native marker sample and attachment.
    private func oldPositionStillCurrent(_ current: Page, ledger: PassiveChatRemountLedger) -> Bool {
        let old = current.anchor
        guard current.origin.isCurrent(boundHandle: scrollHandle),
              let now = registry.sample(rowID: old.rowID, stamp: current.old.stamp, ledger: ledger),
              now.hasSameAttachment(as: old), now.markerID == old.markerID, !now.isAtPhysicalBottom else { return false }
        let pixel = 1 / old.scale
        return abs(now.offsetY - old.offsetY) < pixel && abs(now.viewportY - old.viewportY) < pixel
            && abs(now.rowHeight - old.rowHeight) < pixel
    }

    /// - Input: actual target marker layout callback or immediate proxy publication.
    /// - Output: one coalesced callback on the next main turn.
    /// - What: no polling; a stale reservation cannot clear or drive a newer one.
    /// - Dependencies: exact request ID and actual registry observation.
    private func scheduleResidual(id: UUID) {
        guard page?.id == id, !residualScheduled else { return }
        residualScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.page?.id == id else { return }
            self.residualScheduled = false
            self.applyResidual(id: id)
        }
    }

    /// - Input: one native layout callback after the immediate proxy.
    /// - Output: optional exact absolute residual, at most once.
    /// - What: old row absent/foreign is never chased; exact layout error only.
    /// - Dependencies: unchanged local attachment, stamp, bounds and marker sample.
    private func applyResidual(id: UUID) {
        guard let current = page, current.id == id, current.proxyIssued,
              let publication = current.publication, desired == publication, let ledger,
              isTimely(current), current.origin.hasNoLiveStock(boundHandle: scrollHandle), registry.isAttached(sample: current.anchor, ledger: ledger) else {
            cancelPage()
            return
        }
        let old = current.anchor
        guard let now = registry.sample(rowID: old.rowID, stamp: publication.stamp, ledger: ledger) else { return }
        guard now.hasSameAttachment(as: old), !now.isAtPhysicalBottom else {
            cancelPage()
            return
        }
        let pixel = 1 / old.scale
        let delta = now.viewportY - old.viewportY
        let target = now.offsetY + delta
        if current.resident != nil {
            guard target.isFinite, target >= 0, now.maxOffsetY - target >= pixel else {
                cancelPage()
                return
            }
            // The resident consumer may reveal more on success only after the
            // exact current native row really returns to the signed reading position.
            // End observation before the native command so it cannot issue twice.
            if let observation { registry.clearObservation(observation) }
            observation = nil
            if abs(delta) >= pixel && !registry.scroll(sample: now, targetOffset: target, ledger: ledger) {
                cancelPage()
                return
            }
            let confirmed = registry.sample(rowID: old.rowID, stamp: publication.stamp, ledger: ledger)
            cancelPage(residentAccepted: confirmed.map {
                $0.hasSameAttachment(as: old) && !$0.isAtPhysicalBottom && abs($0.viewportY - old.viewportY) < pixel
            } == true)
            return
        }
        cancelPage()
        if abs(delta) >= pixel, target.isFinite, target >= 0, now.maxOffsetY - target >= pixel {
            _ = registry.scroll(sample: now, targetOffset: target, ledger: ledger)
        }
    }

    /// - Input: the current page reservation.
    /// - Output: true before its finite post-arm correction lifetime.
    /// - What: an unarmed request remains subject to explicit completion/interaction.
    /// - Dependencies: monotonic clock.
    private func isTimely(_ current: Page) -> Bool {
        current.deadline.map { ContinuousClock.now < $0 } ?? true
    }

    /// - Input: newly armed exact page UUID.
    /// - Output: one cancellation-only wake at the bounded correction horizon.
    /// - What: the wake never scrolls and cannot affect any later page.
    /// - Dependencies: monotonic Task.sleep.
    private func scheduleExpiry(id: UUID) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, self.page?.id == id else { return }
            self.cancelPage()
        }
    }

    /// - Input: current local page and actual local cancellation.
    /// - Output: preserve only an unissued direct request UUID until its own completion.
    /// - What: only the matching eventual hook can suppress stock; no stale geometry retained.
    /// - Dependencies: exact request identity and local cancellation.
    private func revokePage() {
        if let current = page, !current.armed { revokedRequestID = current.id }
        cancelPage()
    }

    /// - Input: current local page only.
    /// - Output: drops bounded IDs and removes exact local observation.
    /// - What: cancels expiry; never mutates active feed or global bridge.
    /// - Dependencies: registry and own task.
    private func cancelPage(residentAccepted: Bool = false) {
        let completion = page.flatMap { current in current.resident.map { (current.id, $0.onCompletion) } }
        page = nil
        residualScheduled = false
        if let observation { registry.clearObservation(observation) }
        observation = nil
        expiry?.cancel()
        expiry = nil
        if let completion {
            DispatchQueue.main.async { completion.1(completion.0, residentAccepted) }
        }
    }

}
