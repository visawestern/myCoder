import Foundation
import MyCoderServices

/// One bounded eager ordinary feed's geometry only. The caller must separately
/// validate the actual stored page witness and direct user paging transaction.
/// This ledger never selects, loads, hides, deletes, or modifies canonical rows.
@MainActor
package final class PassiveOrdinaryPrependGeometryLedger {
    package typealias Stamp = PassiveEagerRevealAnchorController.Stamp
    package static let maximumRows = 250

    package struct Scope: Equatable, Sendable {
        package let owner: ChatTurnDisplayPolicy.Owner
        package let projectRoot: String
        package let hydrationVisitID: UUID

        package init(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String, hydrationVisitID: UUID) {
            self.owner = owner
            self.projectRoot = projectRoot
            self.hydrationVisitID = hydrationVisitID
        }

        package static func == (lhs: Scope, rhs: Scope) -> Bool {
            lhs.owner.windowID == rhs.owner.windowID
                && lhs.owner.displayGeneration == rhs.owner.displayGeneration
                && lhs.owner.chatID.utf8.elementsEqual(rhs.owner.chatID.utf8)
                && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
                && lhs.hydrationVisitID == rhs.hydrationVisitID
        }
    }

    /// Exact immutable row IDs from the caller's normal canonical body. This
    /// is neither a storage receipt nor authority for an active operation.
    package struct Publication: Equatable, Sendable {
        package let scope: Scope
        package let stamp: Stamp
        package let rawIDs: [String]
        package let displayedIDs: [String]

        package init?(scope: Scope, stamp: Stamp, rawIDs: [String], displayedIDs: [String]) {
            guard !scope.owner.chatID.isEmpty, !scope.projectRoot.isEmpty,
                  stamp.owner == scope.owner, stamp.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
                  stamp.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
                  Self.valid(rawIDs), Self.valid(displayedIDs),
                  Self.isOrderedSubsequence(displayedIDs, of: rawIDs) else { return nil }
            self.scope = scope
            self.stamp = stamp
            self.rawIDs = rawIDs
            self.displayedIDs = displayedIDs
        }

        package static func == (lhs: Publication, rhs: Publication) -> Bool {
            lhs.scope == rhs.scope && lhs.stamp == rhs.stamp
                && exact(lhs.rawIDs, rhs.rawIDs) && exact(lhs.displayedIDs, rhs.displayedIDs)
        }

        /// - Input: two ordered identity lists. - Output: byte-exact equality.
        /// - What: Unicode canonical equality cannot alias a different persisted ID.
        /// - Dependencies: UTF8 equality.
        fileprivate static func exact(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
        }

        /// - Input: a proposed bounded identity list. - Output: safe IDs only.
        /// - What: rejects duplicates, canonical aliases, empty/NUL/unbounded IDs.
        /// - Dependencies: String UTF8 and Set.
        private static func valid(_ ids: [String]) -> Bool {
            !ids.isEmpty && ids.count <= 250 && Set(ids).count == ids.count
                && ids.allSatisfy { !$0.isEmpty && $0.utf8.count <= 1_024 && !$0.utf8.contains(0) }
        }

        /// - Input: displayed and raw ordered IDs. - Output: exact subsequence.
        /// - What: an ordinary projection may omit rows, not invent or reorder them.
        /// - Dependencies: byte-exact comparison.
        private static func isOrderedSubsequence(_ displayed: [String], of raw: [String]) -> Bool {
            var index = 0
            for id in raw where index < displayed.count {
                if id.utf8.elementsEqual(displayed[index].utf8) { index += 1 }
            }
            return index == displayed.count
        }
    }

    /// Geometry description formed only after the separate ordinary service
    /// sidecar reports an applied direct-user page. No operational payloads.
    package struct Transition: Equatable, Sendable {
        package let requestID: UUID
        package let old: Publication
        package let new: Publication
        package let insertedRawIDs: [String]

        package init?(requestID: UUID, old: Publication, new: Publication, insertedRawIDs: [String]) {
            guard old.scope == new.scope, old.stamp.revision != new.stamp.revision,
                  old.stamp.layoutRevision != new.stamp.layoutRevision,
                  !insertedRawIDs.isEmpty,
                  new.rawIDs.count == old.rawIDs.count + insertedRawIDs.count,
                  Publication.exact(new.rawIDs, insertedRawIDs + old.rawIDs),
                  new.displayedIDs.count > old.displayedIDs.count,
                  Publication.exact(Array(new.displayedIDs.suffix(old.displayedIDs.count)), old.displayedIDs)
                  else { return nil }
            self.requestID = requestID
            self.old = old
            self.new = new
            self.insertedRawIDs = insertedRawIDs
        }

        package static func == (lhs: Transition, rhs: Transition) -> Bool {
            lhs.requestID == rhs.requestID && lhs.old == rhs.old && lhs.new == rhs.new
                && Publication.exact(lhs.insertedRawIDs, rhs.insertedRawIDs)
        }
    }

    package enum FrameResult: Equatable { case rejected, measured, corrected, correctionVetoed }
    private struct Capture {
        let requestID: UUID
        let old: Publication
        let anchor: PassiveEagerRevealAnchorController.Anchor
        var observedSourceRevision: UUID?
    }
    private struct Pending {
        let transition: Transition
        var issued = false
    }

    package let controller = PassiveEagerRevealAnchorController()
    private(set) package var scope: Scope?
    private(set) package var desired: Publication?
    private(set) package var published: Publication?
    private var currentSourceRevision: UUID?
    private var request: UUID?
    private var captured: Capture?
    private var pending: Pending?

    package init() {}

    /// - Input: current mounted ordinary scope, or nil. - Output: cleared old ownership.
    /// - What: only the caller's real visit transition may rotate authority.
    /// - Dependencies: controller frame invalidation.
    package func enter(_ next: Scope?) {
        guard scope != next else { return }
        scope = next
        currentSourceRevision = nil
        desired = nil
        published = nil
        cancelPending(invalidateFrames: true)
    }

    /// - Input: disappearing display's immutable scope. - Output: clears only its own visit.
    /// - What: a delayed disappearance cannot detach a newer scene/chat/visit.
    /// - Dependencies: exact scope comparison.
    package func leave(expectedScope: Scope) {
        guard scope == expectedScope else { return }
        enter(nil)
    }

    /// - Input: actual current published ordinary body. - Output: fresh request UUID or nil.
    /// - What: one direct user page request, no replayable caller-supplied UUID.
    /// - Dependencies: current exact publication.
    package func beginPage(from old: Publication) -> UUID? {
        guard scope == old.scope, currentSourceRevision == old.stamp.layoutRevision,
              desired == old, published == old, request == nil, captured == nil, pending == nil else { return nil }
        let id = UUID()
        request = id
        return id
    }

    /// - Input: exact pending user request, immediately before real prepend.
    /// - Output: captures actual local reader anchor, or no authority.
    /// - What: no movement; old frame/owner must still be exact.
    /// - Dependencies: controller.visibleAnchor.
    package func captureBeforeApply(requestID: UUID) -> Bool {
        guard request == requestID, let old = published, desired == old, scope == old.scope,
              currentSourceRevision == old.stamp.layoutRevision, captured == nil, pending == nil else { return false }
        request = nil
        guard let anchor = controller.visibleAnchor(stamp: old.stamp, presentedIDs: old.displayedIDs) else { return false }
        captured = Capture(requestID: requestID, old: old, anchor: anchor)
        return true
    }

    /// - Input: one actual source event attributed to this captured page, or nil/unrelated.
    /// - Output: true only for the single reserved source publication.
    /// - What: preserve old native frame until applied receipt; every other event fails closed.
    /// - Dependencies: capture and exact source UUID.
    package func observeSourceChange(scope expectedScope: Scope, requestID: UUID?,
                                     previousRevision: UUID?, revision: UUID) -> Bool {
        guard scope == expectedScope, currentSourceRevision == previousRevision,
              previousRevision != revision else { return false }
        currentSourceRevision = revision
        guard var capture = captured, let requestID, capture.requestID == requestID,
              capture.observedSourceRevision == nil, revision != capture.old.stamp.layoutRevision,
              pending == nil else {
            desired = nil
            published = nil
            cancelPending(invalidateFrames: true)
            return false
        }
        capture.observedSourceRevision = revision
        captured = capture
        return true
    }

    /// - Input: exact applied page metadata and actual proposed canonical body IDs.
    /// - Output: one armed local correction, or false without altering canonical feed.
    /// - What: require old layout still current; commit only a contiguous genuine prepend.
    /// - Dependencies: controller.arm/mayPublishArmed.
    package func sealApplied(_ transition: Transition) -> Bool {
        guard let capture = captured, capture.requestID == transition.requestID else { return false }
        captured = nil
        guard capture.old == transition.old, scope == transition.old.scope,
              desired == transition.old, published == transition.old,
              capture.observedSourceRevision == transition.new.stamp.layoutRevision,
              currentSourceRevision == transition.new.stamp.layoutRevision, pending == nil else {
            desired = nil
            published = nil
            cancelPending(invalidateFrames: true)
            return false
        }
        guard controller.arm(capture.anchor, newStamp: transition.new.stamp,
                             expectedPresentedIDs: transition.new.displayedIDs,
                             allowBottom: capture.anchor.isAtPhysicalBottom),
              controller.mayPublishArmed(newStamp: transition.new.stamp,
                                         expectedPresentedIDs: transition.new.displayedIDs) else {
            desired = nil
            published = nil
            cancelPending(invalidateFrames: true)
            return false
        }
        pending = Pending(transition: transition)
        return true
    }

    /// - Input: actual next ordinary canonical body. - Output: whether correction remains armed.
    /// - What: always expose canonical externally; one physical pixel before body vetoes correction.
    /// - Dependencies: current old geometry and exact pending publication.
    package func stageBody(_ publication: Publication) -> Bool {
        guard scope == publication.scope else { return false }
        if currentSourceRevision == nil { currentSourceRevision = publication.stamp.layoutRevision }
        guard currentSourceRevision == publication.stamp.layoutRevision else { return false }
        if var next = pending, next.transition.new == publication {
            if next.issued { return desired == publication }
            if controller.mayPublishArmed(newStamp: publication.stamp, expectedPresentedIDs: publication.displayedIDs) {
                next.issued = true
                pending = next
                desired = publication
                return true
            }
        }
        if desired != publication || pending != nil || captured != nil {
            published = nil
            cancelPending(invalidateFrames: true)
            desired = publication
        }
        return false
    }

    /// - Input: exact deferred native frame/extent packet for actual body.
    /// - Output: measurement or one consumed correction; stale packets cannot move.
    /// - What: no alias, owner or source substitution and no delayed second correction.
    /// - Dependencies: controller.publishFrames and completeIfPublished.
    package func publishFrames(_ packets: [PassiveEagerAnchorFramePacket], publication: Publication,
                               afterMeasurement: (() -> Void)? = nil) -> FrameResult {
        guard scope == publication.scope, currentSourceRevision == publication.stamp.layoutRevision,
              desired == publication else { return .rejected }
        guard controller.publishFrames(packets, stamp: publication.stamp, presentedIDs: publication.displayedIDs) else {
            published = nil
            cancelPending(invalidateFrames: true)
            return .rejected
        }
        published = publication
        afterMeasurement?()
        guard let next = pending, next.issued, next.transition.new == publication else { return .measured }
        pending = nil
        return controller.completeIfPublished() ? .corrected : .correctionVetoed
    }

    /// - Input: a completed/failed read with no matching applied receipt.
    /// - Output: release only that exact request, not a newer user's page.
    /// - What: late failure cannot cancel another request or retain stale metadata.
    /// - Dependencies: request, capture and pending request UUIDs.
    package func cancelPage(requestID: UUID) {
        guard request == requestID || captured?.requestID == requestID
                || pending?.transition.requestID == requestID else { return }
        discardStalePublications()
        cancelPending(invalidateFrames: false)
    }

    /// - Input: actual local reader/nav interaction. - Output: no pending movement.
    /// - What: cancels pending capture and correction without moving the clip.
    /// - Dependencies: controller.cancel.
    package func noteInteraction(scope expectedScope: Scope) {
        guard scope == expectedScope else { return }
        discardStalePublications()
        cancelPending(invalidateFrames: false)
    }

    /// - Input: last observed canonical source UUID. - Output: no stale desired/published receipt.
    /// - What: after applied source change, old packet cannot re-acquire authority on cancellation.
    /// - Dependencies: exact source identity.
    private func discardStalePublications() {
        if desired?.stamp.layoutRevision != currentSourceRevision { desired = nil }
        if published?.stamp.layoutRevision != currentSourceRevision { published = nil }
    }

    /// - Input: whether the current packet is stale. - Output: no pending ownership.
    /// - What: retain no previous page or payload; local controller remains weakly attached.
    /// - Dependencies: controller.cancel/invalidateFrames.
    private func cancelPending(invalidateFrames: Bool) {
        request = nil
        captured = nil
        pending = nil
        if invalidateFrames { controller.invalidateFrames() } else { controller.cancel() }
    }
}
