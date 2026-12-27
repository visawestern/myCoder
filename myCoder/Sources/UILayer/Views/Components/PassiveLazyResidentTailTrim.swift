import Foundation
import MyCoderServices

/// Provisional same-raw lazy presentation trim only. It cannot select stored
/// history, change canonical data, navigate, or use the global scroll bridge.
/// The caller must cancel on genuine local input, source/visit changes, or leave,
/// and fail open on rejection/timeout; no polling or retry command is owned here.
@MainActor
package final class PassiveLazyResidentTailTrim {
    package enum Outcome: Equatable { case awaitingMarker, confirmed, rejected }

    /// The exact rows removed from one genuinely acknowledged lazy body.
    /// This is geometry metadata only, not storage, idle or pool authority.
    @MainActor
    package final class IdleRehideAcknowledgement {
        private weak var registry: PassiveLazyRowRegistry?
        private weak var ledger: PassiveChatRemountLedger?
        private let publication: PassiveLazyPrependRuntime.Publication
        private let sample: PassiveLazyNativeRowSample
        private let viewportEpoch: UInt64
        let expiresAt: ContinuousClock.Instant
        private let removedIDs: [String]

        fileprivate init(publication: PassiveLazyPrependRuntime.Publication,
                         sample: PassiveLazyNativeRowSample, viewportEpoch: UInt64,
                         expiresAt: ContinuousClock.Instant, removedIDs: [String],
                         registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger) {
            self.publication = publication
            self.sample = sample
            self.viewportEpoch = viewportEpoch
            self.expiresAt = expiresAt
            self.removedIDs = removedIDs
            self.registry = registry
            self.ledger = ledger
        }

        /// - Input: current native body, row registry and document ledger.
        /// - Output: byte-exact removed IDs only while this same local geometry is still current.
        /// - What: reject stale, foreign, remounted or moved-away-and-back readers. This
        ///   proves neither actual TextKit detachment nor current store protection/idle policy.
        /// - Dependencies: same weak local owners, exact content publication and geometric epoch.
        package func exactHiddenIDs(current: PassiveLazyPrependRuntime.Publication,
                                    registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger) -> [String]? {
            guard self.registry === registry, self.ledger === ledger, ContinuousClock.now < expiresAt,
                  current.stamp == publication.stamp, current.structuralRevision == publication.structuralRevision,
                  PassiveLazyResidentTailTrim.exact(current.rawIDs, publication.rawIDs),
                  PassiveLazyResidentTailTrim.exact(current.displayedIDs, publication.displayedIDs),
                  let fresh = registry.sample(rowID: sample.rowID, stamp: current.stamp, ledger: ledger),
                  fresh == sample, fresh.isAtPhysicalBottom,
                  let viewport = ledger.currentLazyViewport(lease: fresh.lease),
                  viewport.epoch == viewportEpoch, viewport.sample.isAtPhysicalBottom else { return nil }
            return removedIDs
        }
    }

    private struct Reservation {
        let id: UUID
        let old: PassiveLazyPrependRuntime.Publication
        let expectedIDs: [String]
        let anchor: PassiveLazyNativeRowSample
        let deadline: ContinuousClock.Instant
        let idleRevision: UUID?
        let idleViewportEpoch: UInt64?
        let minimumRetainedLeadIn: Int
        var mayPublish = false
    }

    private var reservation: Reservation?

    package init() {}

    /// - Input: exact currently mounted full native feed and validated passive window.
    /// - Output: a bounded reservation or nil; no scroll or body mutation.
    /// - What: only remove a strict invisible prefix from a genuinely bottom viewport.
    /// - Dependencies: typed window, current lazy registry and local document lease.
    package func arm(window: PassiveChatPresentationWindow, old: PassiveLazyPrependRuntime.Publication,
                     registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger) -> UUID? {
        guard window.owner == old.scope.owner,
              window.owner.chatID.utf8.elementsEqual(old.scope.owner.chatID.utf8),
              Self.exact(window.canonicalIDs, old.displayedIDs) else { return nil }
        return reserve(window: window, old: old, registry: registry, ledger: ledger, idleRevision: nil)
    }

    /// - Input: actual current acknowledged structural suffix and fresh typed narrower idle candidate.
    /// - Output: one explicit provisional native re-hide reservation or nil.
    /// - What: unlike the initial trim, the old body may already be a strict
    ///   canonical suffix after a resident reveal. Require exact old revision,
    ///   same canonical IDs and owner, a strictly smaller suffix, a real
    ///   retained viewport-start marker and at least two retained lead-ins.
    ///   The caller still owns idle/storage/protection checks and input cancellation.
    /// - Dependencies: current structural body, exact local native lease/epoch.
    package func armIdleRehide(currentWindow: PassiveChatPresentationWindow,
                               candidate: PassiveChatPresentationWindow,
                               old: PassiveLazyPrependRuntime.Publication,
                               registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger) -> UUID? {
        guard currentWindow.owner == old.scope.owner, candidate.owner == old.scope.owner,
              currentWindow.owner.chatID.utf8.elementsEqual(old.scope.owner.chatID.utf8),
              candidate.owner.chatID.utf8.elementsEqual(old.scope.owner.chatID.utf8),
              old.structuralRevision == currentWindow.revision, candidate.revision != currentWindow.revision,
              Self.exact(currentWindow.canonicalIDs, candidate.canonicalIDs),
              Self.exact(currentWindow.presentedIDs, old.displayedIDs),
              candidate.hiddenPrefixCount > currentWindow.hiddenPrefixCount else { return nil }
        return reserve(window: candidate, old: old, registry: registry, ledger: ledger,
                       idleRevision: candidate.revision)
    }

    /// - Input: exact admitted old body and shorter typed target, optional explicit idle revision.
    /// - Output: bounded reservation tied to the old native reading geometry.
    /// - What: preserve the original initial-trim conditions; only explicit
    ///   idle re-hide additionally records the exact local scalar epoch so
    ///   one physical pixel away and back still revokes it.
    /// - Dependencies: local registry, remount ledger and exact retained suffix.
    private func reserve(window: PassiveChatPresentationWindow, old: PassiveLazyPrependRuntime.Publication,
                         registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger,
                         idleRevision: UUID?) -> UUID? {
        guard reservation == nil, window.hasHiddenCanonicalRows,
              let last = old.displayedIDs.last, let sample = registry.sample(rowID: last, stamp: old.stamp, ledger: ledger),
              sample.isAtPhysicalBottom, sample.maxOffsetY >= 1 / sample.scale else { return nil }
        let ids = window.presentedIDs
        let minimumLeadIn = idleRevision == nil ? 0 : 2
        guard !ids.isEmpty, ids.count < old.displayedIDs.count,
              Self.exact(ids, Array(old.displayedIDs.suffix(ids.count))),
              let firstVisible = registry.visibleAnchor(stamp: old.stamp, ledger: ledger),
              firstVisible.isAtPhysicalBottom, Self.sameAttachment(firstVisible, sample),
              Self.coversViewportStart(firstVisible),
              Self.hasRetainedLeadIn(firstVisible, ids: ids, minimum: minimumLeadIn) else { return nil }
        let idleEpoch: UInt64?
        if idleRevision != nil {
            guard let current = ledger.currentLazyViewport(lease: sample.lease),
                  current.sample.mapping == sample.mapping, current.sample.offsetY == sample.offsetY,
                  current.sample.maxOffsetY == sample.maxOffsetY, current.sample.scale == sample.scale,
                  current.sample.isAtPhysicalBottom else { return nil }
            idleEpoch = current.epoch
        } else {
            idleEpoch = nil
        }
        let id = UUID()
        reservation = .init(id: id, old: old, expectedIDs: ids, anchor: sample,
                            deadline: ContinuousClock.now + .milliseconds(650),
                            idleRevision: idleRevision, idleViewportEpoch: idleEpoch,
                            minimumRetainedLeadIn: minimumLeadIn)
        return id
    }

    /// - Input: current still-mounted source immediately before first body publication.
    /// - Output: one admission bit; one physical pixel of prior movement revokes.
    /// - What: a delayed proof cannot hide rows after native reader movement.
    /// - Dependencies: exact original publication and old real marker geometry.
    package func mayPublish(id: UUID, old: PassiveLazyPrependRuntime.Publication,
                            registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger) -> Bool {
        guard var pending = reservation, pending.id == id else { return false }
        guard !pending.mayPublish, pending.old == old, ContinuousClock.now < pending.deadline,
              let current = registry.sample(rowID: pending.anchor.rowID, stamp: old.stamp, ledger: ledger),
              current == pending.anchor, current.isAtPhysicalBottom,
              let firstVisible = registry.visibleAnchor(stamp: old.stamp, ledger: ledger),
              firstVisible.isAtPhysicalBottom, Self.sameAttachment(firstVisible, current),
              Self.coversViewportStart(firstVisible),
              Self.hasRetainedLeadIn(firstVisible, ids: pending.expectedIDs, minimum: pending.minimumRetainedLeadIn),
              pending.idleViewportEpoch.map({ ledger.currentLazyViewport(lease: current.lease)?.epoch == $0 }) != false else {
            cancel(id: id)
            return false
        }
        pending.mayPublish = true
        reservation = pending
        return true
    }

    /// - Input: exact new published same-source suffix and current real last-row marker.
    /// - Output: pending/no marker, one confirmed local native bottom, or fail-open rejection.
    /// - What: consumes before any initial-trim local clip correction. Idle re-hide
    ///   never pins an away reader after body publication.
    /// - Dependencies: same native attachment, source/raw IDs, current marker and local cancellation.
    package func acknowledge(id: UUID, new: PassiveLazyPrependRuntime.Publication,
                             registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger) -> Outcome {
        guard let pending = reservation, pending.id == id else { return .rejected }
        guard pending.mayPublish, ContinuousClock.now < pending.deadline,
              pending.old.scope == new.scope, pending.old.stamp.sourceRevision == new.stamp.sourceRevision,
              pending.old.stamp != new.stamp, Self.exact(pending.old.rawIDs, new.rawIDs),
              pending.idleRevision.map({ new.structuralRevision == $0 }) != false,
              Self.exact(pending.expectedIDs, new.displayedIDs), registry.stamp == new.stamp,
              registry.isAttached(sample: pending.anchor, ledger: ledger) else {
            cancel(id: id)
            return .rejected
        }
        guard let sample = registry.sample(rowID: pending.anchor.rowID, stamp: new.stamp, ledger: ledger) else {
            return .awaitingMarker
        }
        guard Self.sameAttachment(sample, pending.anchor),
              sample.maxOffsetY <= pending.anchor.maxOffsetY else {
            cancel(id: id)
            return .rejected
        }
        cancel(id: id)
        if !sample.isAtPhysicalBottom {
            // An idle re-hide cannot resume follow after publication: the
            // reader may now be even one physical pixel away from the bottom.
            guard pending.idleRevision == nil,
                  registry.scroll(sample: sample, targetOffset: sample.maxOffsetY, ledger: ledger) else { return .rejected }
        }
        guard let confirmed = registry.sample(rowID: pending.anchor.rowID, stamp: new.stamp, ledger: ledger),
              Self.sameAttachment(confirmed, pending.anchor), confirmed.isAtPhysicalBottom else { return .rejected }
        return .confirmed
    }

    /// - Input: explicit idle re-hide reservation and the actual later native body.
    /// - Output: native outcome and an exact geometry-only acknowledgement, if demonstrable.
    /// - What: do not manufacture a release receipt for initial trim, prepublication, or
    ///   an unmeasured/foreign/stale native body. Never touch either cache or canonical rows.
    ///   Native teardown may complete later in the run loop. Its four-second
    ///   receipt begins at confirmation, independently of the mount timeout.
    /// - Dependencies: exclusive native acknowledgement and actual post-correction viewport.
    package func acknowledgeIdleRehide(
        id: UUID, new: PassiveLazyPrependRuntime.Publication,
        registry: PassiveLazyRowRegistry, ledger: PassiveChatRemountLedger
    ) -> (Outcome, IdleRehideAcknowledgement?) {
        guard let pending = reservation, pending.id == id, pending.idleRevision != nil else {
            return (.rejected, nil)
        }
        let outcome = acknowledge(id: id, new: new, registry: registry, ledger: ledger)
        guard outcome == .confirmed,
              let sample = registry.sample(rowID: pending.anchor.rowID, stamp: new.stamp, ledger: ledger),
              sample.isAtPhysicalBottom,
              let viewport = ledger.currentLazyViewport(lease: sample.lease),
              viewport.sample.isAtPhysicalBottom, viewport.sample.mapping == sample.mapping,
              viewport.sample.offsetY == sample.offsetY, viewport.sample.maxOffsetY == sample.maxOffsetY,
              viewport.sample.scale == sample.scale else { return (outcome, nil) }
        let removed = pending.old.displayedIDs.prefix(pending.old.displayedIDs.count - new.displayedIDs.count)
        return (outcome, .init(publication: new, sample: sample, viewportEpoch: viewport.epoch,
                               expiresAt: ContinuousClock.now + .seconds(4), removedIDs: Array(removed),
                               registry: registry, ledger: ledger))
    }

    /// - Input: exact reservation ID, from owner-local cancellation/deadline.
    /// - Output: revoke only that reservation; no native work.
    /// - What: real reader input, seek, source/owner invalidation must call this before any later acknowledgement.
    /// - Dependencies: matching UUID.
    package func cancel(id: UUID) {
        if reservation?.id == id { reservation = nil }
    }

    /// - Input: two ordered IDs; - Output: byte-exact equality.
    /// - What: reject canonical Unicode aliases. - Dependencies: UTF-8.
    private static func exact(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    /// - Input: actual retained topmost marker. - Output: true only when it covers the native viewport start.
    /// - What: an unmeasured visible prefix is not inferred absent from a partial lazy registry.
    /// - Dependencies: native signed row position and physical extent.
    private static func coversViewportStart(_ sample: PassiveLazyNativeRowSample) -> Bool {
        sample.viewportY <= 0 && sample.viewportY + sample.rowHeight > 0
    }

    /// - Input: actual viewport-start marker and exact retained suffix.
    /// - Output: whether enough retained native-row predecessors are logically present.
    /// - What: initial trim keeps its existing membership guard; explicit
    ///   re-hide requires two retained lead-in rows before this marker.
    /// - Dependencies: byte-exact ordered row IDs.
    private static func hasRetainedLeadIn(_ sample: PassiveLazyNativeRowSample,
                                          ids: [String], minimum: Int) -> Bool {
        guard let index = ids.firstIndex(where: { $0.utf8.elementsEqual(sample.rowID.utf8) }) else { return false }
        return index >= minimum
    }

    /// - Input: two native samples; - Output: exact document/clip/window/scale/viewport agreement.
    /// - What: no correction after native replacement or resize. - Dependencies: remount lease.
    private static func sameAttachment(_ a: PassiveLazyNativeRowSample, _ b: PassiveLazyNativeRowSample) -> Bool {
        a.lease == b.lease && a.mapping == b.mapping && a.scale == b.scale && a.viewportHeight == b.viewportHeight
    }
}
