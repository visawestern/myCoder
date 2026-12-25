import AppKit
import Foundation
import MyCoderServices

/// Ordinary local eager scroll geometry, not an additional history loader.
/// The canonical page and stock height compensation are unchanged. After the
/// exact owned legacy prepend, a single absolute row-relative residual may
/// correct unrelated tail growth; no data/operation/export context is owned.
@MainActor
package final class PassiveOrdinaryPrependRuntime {
    package typealias Geometry = PassiveOrdinaryPrependGeometryLedger
    package typealias Publication = Geometry.Publication
    private struct Request {
        let id: UUID
        let old: Publication
        var lease: ChatScrollLegacyPrependLease?
        var observedSourceRevision: UUID?
        var issued = false
    }

    private struct Legacy {
        let lease: ChatScrollLegacyPrependLease
        let old: Publication
        let deadline: ContinuousClock.Instant
        var observedSourceRevision: UUID?
        var newPublication: Publication?
    }

    package let geometry = Geometry()
    private(set) package var baseScope: Geometry.Scope?
    private(set) package var scope: Geometry.Scope?
    private var request: Request?
    private var legacy: Legacy?
    private var frameSubmission: UUID?
    private(set) package var lastResidualResult: Geometry.FrameResult?

    package init() {}

    package var hasPendingPage: Bool { request != nil }
    package var hasOwnedLegacyRowLease: Bool {
        guard let legacy, ContinuousClock.now < legacy.deadline,
              ChatScrollBridge.shared.ownsLegacyPrepend(legacy.lease) else { return false }
        let now = Date()
        return ChatScrollBridge.shared.prependAnchor.map { now < $0.expiresAt } == true
            || ChatScrollBridge.shared.prependRowAnchor.map { now < $0.expiresAt } == true
    }

    /// - Input: actual ordinary branch's immutable panel owner and raw/display IDs.
    /// - Output: bounded ordinary geometry publication; never alters the canonical feed.
    /// - What: independent ordinary display generation and exact same-body stamp.
    /// - Dependencies: Geometry.Publication and current owner-local ledger.
    package func stageBody(baseScope: Geometry.Scope, sourceRevision: UUID,
                           rawIDs: [String], displayedIDs: [String]) -> Publication? {
        if self.baseScope != baseScope {
            suspend()
            self.baseScope = baseScope
            let owner = ChatTurnDisplayPolicy.Owner(windowID: baseScope.owner.windowID,
                chatID: baseScope.owner.chatID, displayGeneration: UUID())
            let visit = Geometry.Scope(owner: owner, projectRoot: baseScope.projectRoot,
                                       hydrationVisitID: baseScope.hydrationVisitID)
            scope = visit
            geometry.enter(visit)
        }
        guard let scope else { return nil }
        let oldDesired = geometry.desired
        let stamp: Geometry.Stamp
        if let oldDesired, oldDesired.scope == scope, oldDesired.stamp.layoutRevision == sourceRevision,
           exactIDs(oldDesired.rawIDs, rawIDs), exactIDs(oldDesired.displayedIDs, displayedIDs) {
            stamp = oldDesired.stamp
        } else {
            stamp = .init(owner: scope.owner, revision: UUID(), layoutRevision: sourceRevision,
                          projectRoot: scope.projectRoot)
        }
        guard let publication = Publication(scope: scope, stamp: stamp, rawIDs: rawIDs, displayedIDs: displayedIDs) else {
            suspend()
            return nil
        }
        prepareLegacyPublication(publication)
        prepareResidualIfOwned(publication)
        let armed = geometry.stageBody(publication)
        if request?.issued == true, !armed { abandonRequest() }
        return publication
    }

    /// - Input: direct ordinary local page invocation, before the existing async read.
    /// - Output: optional geometry-only request identity.
    /// - What: no loading or source policy; no current exact native publication means stock only.
    /// - Dependencies: local geometry ledger.
    package func beginPage() -> UUID? {
        guard request == nil, let old = geometry.published, let id = geometry.beginPage(from: old) else { return nil }
        lastResidualResult = nil
        request = Request(id: id, old: old)
        return id
    }

    /// - Input: completed stock page and its optional local geometry request.
    /// - Output: releases unconsumed request only on failure/no hook.
    /// - What: never changes the page result or cancels an already armed stock bridge anchor.
    /// - Dependencies: exact request UUID.
    package func finishPage(requestID: UUID?, applied: Bool) {
        guard let requestID, let current = request, current.id == requestID else { return }
        if !applied || current.lease == nil { abandonRequest() }
    }

    /// - Input: actual existing will-prepend hook and unchanged navigator frames.
    /// - Output: true when this known local mapping handled stock arming.
    /// - What: keep stock height/row correction, add only a later owned absolute residual.
    ///   A known local mapping must never arm a foreign globally attached clip.
    /// - Dependencies: exact actual local mapping, scoped legacy bridge lease.
    package func armWillPrepend(rowFrames: [String: CGRect]) -> Bool {
        guard let scope, let old = geometry.published, old.scope == scope, geometry.desired == old,
              let mapping = geometry.controller.currentPrependMapping() else { return false }
        let captured = request.map { $0.old == old && geometry.captureBeforeApply(requestID: $0.id) } == true
        let lease = ChatScrollBridge.shared.armPrependAnchorOwned(rowFrames: rowFrames, expectedMapping: mapping)
        // Bounded by the existing row-anchor window, even if no user row was
        // visible and the old fallback only has the shorter height anchor.
        legacy = lease.map { Legacy(lease: $0, old: old, deadline: ContinuousClock.now + .milliseconds(600)) }
        if captured, let lease, var current = request {
            current.lease = lease
            request = current
        } else {
            abandonRequest()
        }
        // If a known mapping mismatches the global bridge, do not arm another
        // window via the old unscoped fallback. The canonical page still applies.
        return true
    }

    /// - Input: actual ordinary source publisher's previous/new revision and current panel identity.
    /// - Output: at most one matched source event, or canceled residual.
    /// - What: unrelated data/nav publisher retires this exact owned lease and local proof.
    /// - Dependencies: exact base visit and geometry source fence.
    package func sourceChanged(baseScope expectedBase: Geometry.Scope, previousRevision: UUID, revision: UUID) {
        guard baseScope == expectedBase, let scope else { return }
        frameSubmission = nil
        var matched: ChatScrollLegacyPrependLease?
        if var current = legacy, current.observedSourceRevision == nil,
           current.old.stamp.layoutRevision == previousRevision,
           ContinuousClock.now < current.deadline, ChatScrollBridge.shared.ownsLegacyPrepend(current.lease) {
            current.observedSourceRevision = revision
            legacy = current
            matched = current.lease
        } else {
            retireLegacy()
        }
        if var current = request, let lease = current.lease, lease == matched,
           current.observedSourceRevision == nil, current.old.stamp.layoutRevision == previousRevision,
           geometry.observeSourceChange(scope: scope, requestID: current.id,
                                        previousRevision: previousRevision, revision: revision) {
            current.observedSourceRevision = revision
            request = current
            return
        }
        _ = geometry.observeSourceChange(scope: scope, requestID: nil,
                                         previousRevision: previousRevision, revision: revision)
        abandonRequest()
    }

    /// - Input: actual proposed new ordinary body. - Output: exact stock lease provenance or retired stale lease.
    /// - What: one matched source event and strict raw prepend, including projections
    ///   that change other display rows; only the real retained old row may correct.
    /// - Dependencies: current owned legacy lease and actual canonical publication.
    private func prepareLegacyPublication(_ publication: Publication) {
        guard var current = legacy else { return }
        guard ContinuousClock.now < current.deadline, ChatScrollBridge.shared.ownsLegacyPrepend(current.lease) else {
            retireLegacy()
            abandonRequest()
            return
        }
        if let new = current.newPublication {
            if new != publication { retireLegacy() }
            return
        }
        if publication == current.old { return }
        guard current.observedSourceRevision == publication.stamp.layoutRevision,
              current.old.scope == publication.scope, publication.rawIDs.count > current.old.rawIDs.count,
              exactIDs(Array(publication.rawIDs.suffix(current.old.rawIDs.count)), current.old.rawIDs) else {
            retireLegacy()
            return
        }
        current.newPublication = publication
        legacy = current
    }

    /// - Input: first actual next ordinary canonical publication.
    /// - Output: optional residual arm while old native frames remain real.
    /// - What: exact contiguous raw AND displayed prefix, not page count or document height.
    /// - Dependencies: scoped legacy lease and Geometry.Transition.
    private func prepareResidualIfOwned(_ publication: Publication) {
        guard var current = request, let lease = current.lease else { return }
        if current.issued {
            if geometry.desired != publication { abandonRequest() }
            return
        }
        guard current.observedSourceRevision == publication.stamp.layoutRevision else {
            if publication.stamp.layoutRevision != current.old.stamp.layoutRevision { abandonRequest() }
            return
        }
        let old = current.old
        guard publication.rawIDs.count > old.rawIDs.count,
              legacy?.lease == lease, legacy?.newPublication == publication,
              legacy.map({ ContinuousClock.now < $0.deadline }) == true,
              ChatScrollBridge.shared.ownsLegacyPrepend(lease),
              let transition = Geometry.Transition(requestID: current.id, old: old, new: publication,
                  insertedRawIDs: Array(publication.rawIDs.prefix(publication.rawIDs.count - old.rawIDs.count))),
              geometry.sealApplied(transition) else {
            abandonRequest()
            return
        }
        current.issued = true
        request = current
    }

    /// - Input: exact actual SwiftUI row+extent packets for the ordinary body.
    /// - Output: latest deferred local measurement/residual; no per-scroll publishing.
    /// - What: same source/attachment and one exact pending lease only.
    /// - Dependencies: local packet and scoped bridge ownership.
    package func scheduleFrames(_ packets: [PassiveEagerAnchorFramePacket], publication: Publication) {
        guard geometry.desired == publication else { return }
        let submission = UUID()
        frameSubmission = submission
        DispatchQueue.main.async { [weak self] in
            guard let self, self.frameSubmission == submission, self.geometry.desired == publication else { return }
            self.frameSubmission = nil
            self.publishFrames(packets, publication: publication)
        }
    }

    /// - Input: the deferred coherent actual publication. - Output: one exact residual or stock fallback.
    /// - What: residual is an absolute row target after any legacy compensation, never another height delta.
    /// - Dependencies: local controller and exact legacy lease.
    private func publishFrames(_ packets: [PassiveEagerAnchorFramePacket], publication: Publication) {
        guard geometry.desired == publication else { return }
        let rowLease = currentRowLease(for: publication)
        let residual = request.flatMap { current -> ChatScrollLegacyPrependLease? in
            guard current.issued, let lease = current.lease, lease == rowLease else { return nil }
            return lease
        }
        if residual == nil, request?.issued == true { abandonRequest() }
        let result = geometry.publishFrames(packets, publication: publication) {
            // Only after the actual all-row + extent packet was validated.
            // The old stock target still uses its original rowFrames anchor.
            guard let rowLease, ChatScrollBridge.shared.ownsLegacyPrepend(rowLease) else { return }
            let exactFrames = Dictionary(uniqueKeysWithValues: packets.filter { $0.kind == .row }.map { ($0.rowID, $0.rect) })
            _ = ChatScrollBridge.shared.correctPrependRowOwned(frames: exactFrames, lease: rowLease)
        }
        if let residual {
            lastResidualResult = result
            if result == .corrected, legacy?.lease == residual { retireLegacy() }
            request = nil
        }
    }

    /// - Input: exact current body whose active row frames were reported.
    /// - Output: true when legacy row residual must wait for exact stamped packet.
    /// - What: never let an unscoped/delayed row dictionary correct this owned lease.
    /// - Dependencies: actual native mapping and original bridge token.
    package func deferOwnedLegacyRowCorrection(for publication: Publication) -> Bool {
        currentRowLease(for: publication) != nil
    }

    /// - Input: exact current ordinary body. - Output: same native scoped legacy lease, or nil.
    /// - What: verify current document mapping as well as bridge request token.
    /// - Dependencies: local controller and scoped owner match.
    private func currentRowLease(for publication: Publication) -> ChatScrollLegacyPrependLease? {
        guard geometry.desired == publication, let current = legacy,
              current.newPublication == publication else { return nil }
        guard ContinuousClock.now < current.deadline,
              geometry.controller.currentPrependMapping() == current.lease.mapping,
              ChatScrollBridge.shared.ownsLegacyPrepend(current.lease) else {
            retireLegacy()
            abandonRequest()
            return nil
        }
        return current.lease
    }

    /// - Input: actual local interaction from the current panel. - Output: no pending residual movement.
    /// - What: actual reader input retires only this exact owned legacy lease and local correction.
    /// - Dependencies: local controller cancellation.
    package func noteInteraction(expectedScope: Geometry.Scope? = nil) {
        if let expectedScope, scope != expectedScope { return }
        frameSubmission = nil
        retireLegacy()
        abandonRequest()
        if let scope { geometry.noteInteraction(scope: scope) }
    }

    /// - Input: exact mounted ordinary visit that disappeared. - Output: clears only that visit.
    /// - What: no old appearance callback can detach a new native visit.
    /// - Dependencies: exact local display generation.
    package func leave(expectedScope: Geometry.Scope) {
        guard scope == expectedScope else { return }
        suspend()
    }

    /// - Input: ordinary branch not active (structural, lazy, browser). - Output: no local ordinary state.
    /// - What: one marker/controller at a time; retire only own legacy token.
    /// - Dependencies: geometry.leave.
    package func suspend() {
        abandonRequest()
        retireLegacy()
        if let scope { geometry.leave(expectedScope: scope) }
        scope = nil
        baseScope = nil
        frameSubmission = nil
    }

    /// - Input: current owned legacy token, not any global current anchor.
    /// - Output: retire only this exact reservation on input, unrelated source or leave.
    /// - What: same-page local proof failure does not call this; stock fallback stays scoped.
    /// - Dependencies: finishPrependIfOwned exact token.
    private func retireLegacy() {
        if let legacy { _ = ChatScrollBridge.shared.finishPrependIfOwned(legacy.lease) }
        legacy = nil
    }

    /// - Input: local residual request state. - Output: only local authority canceled.
    /// - What: a failed/late residual leaves the exact stock legacy fallback intact.
    /// - Dependencies: geometry.cancelPage and local UUID.
    private func abandonRequest() {
        if let request { geometry.cancelPage(requestID: request.id) }
        request = nil
    }

    /// - Input: ordered IDs. - Output: byte-exact equality.
    /// - What: prevents a Unicode-equivalent alias from inheriting an anchor.
    /// - Dependencies: UTF-8.
    private func exactIDs(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }
}
