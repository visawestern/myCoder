import Foundation
import SwiftUI
import MyCoderServices

/// One local lazy feed's optional direct-page correction. It owns only bounded
/// row identities and native scalar receipts; no canonical payload or scroll bridge.
@MainActor
package final class PassiveLazyPrependRuntime {
    package typealias Scope = PassiveOrdinaryPrependRuntime.Geometry.Scope

    package struct Publication: Equatable {
        package let scope: Scope
        package let stamp: PassiveLazyPrependStamp
        package let rawIDs: [String]
        package let displayedIDs: [String]

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.scope == rhs.scope && lhs.stamp == rhs.stamp
                && PassiveLazyPrependRuntime.exact(lhs.rawIDs, rhs.rawIDs)
                && PassiveLazyPrependRuntime.exact(lhs.displayedIDs, rhs.displayedIDs)
        }
    }

    private struct Page {
        let id: UUID
        let old: Publication
        let anchor: PassiveLazyNativeRowSample
        var armed = false
        var sourceRevision: UUID?
        var publication: Publication?
        var proxyIssued = false
        var deadline: ContinuousClock.Instant?
    }

    package let registry = PassiveLazyRowRegistry()
    private(set) package var scope: Scope?
    private var desired: Publication?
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
                           ledger: PassiveChatRemountLedger) -> Publication? {
        if self.scope != scope || self.ledger !== ledger {
            suspend()
            self.scope = scope
            self.ledger = ledger
        }
        guard Self.valid(rawIDs), Self.valid(displayedIDs), Self.ordered(displayedIDs, in: rawIDs) else {
            suspend()
            return nil
        }
        if let desired, desired.stamp.sourceRevision == sourceRevision,
           Self.exact(desired.rawIDs, rawIDs), Self.exact(desired.displayedIDs, displayedIDs) {
            return desired
        }
        let stamp = PassiveLazyPrependStamp(owner: scope.owner, projectRoot: scope.projectRoot,
            hydrationVisitID: scope.hydrationVisitID, sourceRevision: sourceRevision, revision: UUID())
        let publication = Publication(scope: scope, stamp: stamp, rawIDs: rawIDs, displayedIDs: displayedIDs)
        acceptNewPublication(publication, ledger: ledger)
        desired = publication
        registry.enter(stamp: stamp)
        return publication
    }

    /// - Input: new lazy publication before its native views are updated.
    /// - Output: exact one-shot new page binding, otherwise canceled.
    /// - What: require old native position unchanged and both raw/display strict prepend.
    /// - Dependencies: page receipt, exact byte ordering, old local marker.
    private func acceptNewPublication(_ publication: Publication, ledger: PassiveChatRemountLedger) {
        guard var current = page else { return }
        guard current.armed, current.publication == nil, current.sourceRevision == publication.stamp.sourceRevision,
              current.old.scope == publication.scope, isTimely(current), noLiveStockAnchor(),
              Self.isStrictPrepend(current.old.rawIDs, publication.rawIDs),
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
        guard page == nil, revokedRequestID == nil, let old = desired, let ledger,
              let anchor = registry.visibleAnchor(stamp: old.stamp, ledger: ledger),
              !anchor.isAtPhysicalBottom,
              old.displayedIDs.contains(where: { Self.exactID($0, anchor.rowID) }) else { return nil }
        let id = UUID()
        page = Page(id: id, old: old, anchor: anchor)
        return id
    }

    /// - Input: real existing will-prepend hook carrying its exact direct request UUID.
    /// - Output: true for the local reservation or exact revoked invocation; stock-free.
    /// - What: does not clear or modify any global bridge; the canonical page still applies.
    /// - Dependencies: unchanged local position, current owner and exact marker.
    package func armWillPrepend(requestID: UUID) -> Bool {
        if revokedRequestID == requestID { return true }
        guard var current = page, current.id == requestID, !current.armed else { return false }
        // Existing stock compensation is independent authority; don't combine
        // it with a new local command or disarm it from another panel.
        guard noLiveStockAnchor() else {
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
        guard var current = page, current.armed, isTimely(current),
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
        guard let current = page, current.id == requestID else { return }
        if !applied || !current.armed { cancelPage() }
    }

    /// - Input: exact new actual body and its local nonanimated ScrollViewReader proxy.
    /// - Output: one immediate alignment command at most.
    /// - What: never a delayed retry or global bridge command; a missing tall row
    ///   may only receive the later exact native residual once it materializes.
    /// - Dependencies: new publication, exact retained attachment, old row geometry.
    package func issueProxy(for publication: Publication, proxy: (String, UnitPoint) -> Void) {
        guard var current = page, current.publication == publication,
              desired == publication, !current.proxyIssued, isTimely(current), noLiveStockAnchor(), let ledger,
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
        ledger = nil
    }

    /// - Input: reserved old sample and still-mounted local ledger.
    /// - Output: whether old geometry has remained unchanged to one physical pixel.
    /// - What: any physical movement or missing/changed row revokes before publication.
    /// - Dependencies: exact native marker sample and attachment.
    private func oldPositionStillCurrent(_ current: Page, ledger: PassiveChatRemountLedger) -> Bool {
        let old = current.anchor
        guard let now = registry.sample(rowID: old.rowID, stamp: current.old.stamp, ledger: ledger),
              sameAttachment(now, old), now.markerID == old.markerID, !now.isAtPhysicalBottom else { return false }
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
              isTimely(current), noLiveStockAnchor(), registry.isAttached(sample: current.anchor, ledger: ledger) else {
            cancelPage()
            return
        }
        let old = current.anchor
        guard let now = registry.sample(rowID: old.rowID, stamp: publication.stamp, ledger: ledger) else { return }
        guard sameAttachment(now, old), !now.isAtPhysicalBottom else {
            cancelPage()
            return
        }
        let pixel = 1 / old.scale
        let delta = now.viewportY - old.viewportY
        let target = now.offsetY + delta
        cancelPage()
        if abs(delta) >= pixel, target.isFinite, target >= 0, now.maxOffsetY - target >= pixel {
            _ = registry.scroll(sample: now, targetOffset: target, ledger: ledger)
        }
    }

    /// - Input: two native scalar samples from the exact known panel.
    /// - Output: true for same local attachment/scale/viewport extent.
    /// - What: no cross-window, remount, or resized viewport correction.
    /// - Dependencies: remount lease and native mapping.
    private func sameAttachment(_ lhs: PassiveLazyNativeRowSample, _ rhs: PassiveLazyNativeRowSample) -> Bool {
        lhs.lease == rhs.lease && lhs.mapping == rhs.mapping
            && lhs.scale == rhs.scale && lhs.scale.isFinite && lhs.scale > 0
            && lhs.viewportHeight == rhs.viewportHeight
    }

    /// - Input: current read-only stock bridge compensation lifetime.
    /// - Output: true only when no active legacy height/row anchor remains.
    /// - What: an uncertain or other-scene stock reservation vetoes local takeover;
    ///   never clears, acquires, or changes the global bridge.
    /// - Dependencies: existing legacy expiry timestamps.
    private func noLiveStockAnchor() -> Bool {
        let bridge = ChatScrollBridge.shared
        let now = Date()
        return bridge.prependAnchor.map { now < $0.expiresAt } != true
            && bridge.prependRowAnchor.map { now < $0.expiresAt } != true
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
    private func cancelPage() {
        page = nil
        residualScheduled = false
        if let observation { registry.clearObservation(observation) }
        observation = nil
        expiry?.cancel()
        expiry = nil
    }

    /// - Input: two persisted IDs. - Output: byte-exact identity.
    /// - What: rejects Unicode canonical aliases. - Dependencies: String.UTF8View.
    private nonisolated static func exactID(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    /// - Input: ordered ID lists. - Output: byte-exact equality.
    /// - What: no canonical-equivalent aliasing. - Dependencies: exactID.
    private nonisolated static func exact(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { exactID($0.0, $0.1) }
    }

    /// - Input: one bounded list. - Output: exact unique valid row identities.
    /// - What: prevents duplicate and oversize provenance. - Dependencies: UTF8, Set.
    private nonisolated static func valid(_ ids: [String]) -> Bool {
        !ids.isEmpty && ids.count <= 4096 && Set(ids).count == ids.count
            && ids.allSatisfy { !$0.isEmpty && $0.utf8.count <= 1024 && !$0.utf8.contains(0) }
    }

    /// - Input: projected and canonical IDs. - Output: exact ordered subsequence.
    /// - What: no hidden projection authority inferred. - Dependencies: exactID.
    private nonisolated static func ordered(_ displayed: [String], in raw: [String]) -> Bool {
        var index = 0
        for id in raw where index < displayed.count {
            if exactID(id, displayed[index]) { index += 1 }
        }
        return index == displayed.count
    }

    /// - Input: previous and new IDs. - Output: true only for strict front insertion.
    /// - What: does not tolerate unrelated changes. - Dependencies: exact.
    private nonisolated static func isStrictPrepend(_ old: [String], _ new: [String]) -> Bool {
        new.count > old.count && zip(new.suffix(old.count), old).allSatisfy { exactID($0.0, $0.1) }
    }
}
