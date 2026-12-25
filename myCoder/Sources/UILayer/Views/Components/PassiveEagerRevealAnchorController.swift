import AppKit
import SwiftUI
import MyCoderServices

/// Passive, panel-local eager reveal anchor. Uses one real document marker
/// and a complete tagged content-coordinate frame packet. No global bridge,
/// model/action state, per-scroll frame scan, or Observable publication.
@MainActor
package final class PassiveEagerRevealAnchorController {
    package struct Stamp: Equatable, Sendable {
        package let owner: ChatTurnDisplayPolicy.Owner
        package let revision: UUID
        package let layoutRevision: UUID
        package let projectRoot: String

        package init(owner: ChatTurnDisplayPolicy.Owner, revision: UUID,
                     layoutRevision: UUID, projectRoot: String) {
            self.owner = owner
            self.revision = revision
            self.layoutRevision = layoutRevision
            self.projectRoot = projectRoot
        }
    }

    package struct Anchor: Equatable {
        package let rowID: String
        package let visibleIDs: Set<String>
        package let isAtPhysicalBottom: Bool
        package var isScrollable: Bool { geometry.maxOffsetY >= geometry.pixel }
        fileprivate let stamp: Stamp
        fileprivate let viewportY: CGFloat
        fileprivate let geometry: NativeGeometry
        fileprivate let interaction: UUID
        fileprivate let attachment: UUID
    }

    fileprivate typealias NativeGeometry = PassiveEagerNativeGeometry

    private final class Attachment {
        weak var marker: NSView?
        weak var scroll: NSScrollView?
        weak var clip: NSClipView?
        weak var document: NSView?
        weak var window: NSWindow?
        weak var ledger: PassiveChatRemountLedger?
        let lease: PassiveChatRemountLedger.Lease
        let owner: ChatTurnDisplayPolicy.Owner
        let token: UUID
        var proposal: CGSize?
        var closing = false

        init(marker: NSView, scroll: NSScrollView, clip: NSClipView, document: NSView, window: NSWindow,
             ledger: PassiveChatRemountLedger, lease: PassiveChatRemountLedger.Lease,
             owner: ChatTurnDisplayPolicy.Owner, token: UUID, proposal: CGSize?) {
            self.marker = marker
            self.scroll = scroll
            self.clip = clip
            self.document = document
            self.window = window
            self.ledger = ledger
            self.lease = lease
            self.owner = owner
            self.token = token
            self.proposal = proposal
        }
    }

    private struct Batch {
        let stamp: Stamp
        let ids: [String]
        let frames: [String: CGRect]
        let attachment: UUID
        let geometry: NativeGeometry
    }

    private struct Pending {
        let anchor: Anchor
        let stamp: Stamp
        let ids: [String]
        /// A trim can intentionally pin a confirmed old tail; a prepend
        /// must preserve the old visible row even if concurrent tail grows.
        let pinBottom: Bool
    }

    private var attachment: Attachment?
    private var batch: Batch?
    private var pending: Pending?
    private var interaction = UUID()
    private let viewportTracker = PassiveEagerViewportTracker()
    private weak var nativeViewportWake: PassiveEagerViewportWake?

    package init() {}

    /// - Input: the existing document remount marker's exact native attachment.
    /// - Output: no value; keeps weak references and one opaque attachment token.
    /// - What: changing native attachment invalidates all prior frame authority.
    /// - Dependencies: Attachment, invalidateFrames.
    package func attach(marker: NSView, scroll: NSScrollView, clip: NSClipView,
                        document: NSView, window: NSWindow, ledger: PassiveChatRemountLedger,
                        lease: PassiveChatRemountLedger.Lease,
                        owner: ChatTurnDisplayPolicy.Owner, token: UUID, proposal: CGSize?) {
        if let attachment, attachment.token == token, attachment.lease == lease,
           attachment.owner == owner, attachment.ledger === ledger,
           attachment.marker === marker, attachment.scroll === scroll,
           attachment.clip === clip, attachment.document === document, attachment.window === window {
            attachment.proposal = proposal
            return
        }
        invalidateFrames()
        attachment = Attachment(marker: marker, scroll: scroll, clip: clip, document: document,
                                window: window, ledger: ledger, lease: lease,
                                owner: owner, token: token, proposal: proposal)
        _ = viewportTracker.observe(nil)
        nativeViewportWake = nil
    }

    /// - Input: exact native attachment token; - Output: cheap local transition signal.
    /// - What: records scalar geometry only, without a row scan. - Dependencies: viewportTracker.
    package func observeNativeViewport(token: UUID) -> PassiveEagerViewportSignal {
        guard attachment?.token == token else { return .none }
        return viewportTracker.observe(viewportSample())
    }

    /// - Input: existing marker wake and exact attachment. - Output: weak local linkage.
    /// - What: rejects a stale marker without touching other displays. - Dependencies: Attachment.
    func bindViewportWake(_ wake: PassiveEagerViewportWake, token: UUID) {
        guard attachment?.token == token else { return }
        nativeViewportWake = wake
    }

    /// - Input: genuine owner-local reader interaction. - Output: one settled wake, not authority.
    /// - What: reuses the native marker debounce even if input did not move the clip.
    /// - Dependencies: current native attachment, viewportSample, PassiveEagerViewportWake.
    package func requestViewportInputSettle() {
        guard let attachment, let wake = nativeViewportWake else { return }
        guard viewportSample() != nil else {
            wake.observe(token: attachment.token)
            return
        }
        wake.requestInputSettle(token: attachment.token)
    }

    /// - Input: exact local closing attachment token. - Output: no value.
    /// - What: vetoes viewport authority before AppKit updates visibility; normal scroll is unaffected.
    /// - Dependencies: Attachment, viewportTracker.
    package func noteNativeWindowClosing(token: UUID) {
        guard let attachment, attachment.token == token else { return }
        attachment.closing = true
        _ = viewportTracker.observe(nil)
    }

    /// - Input: exact current publication. - Output: live owner-local viewport authority or nil.
    /// - What: checks actual visible native attachment and coherent frames only on explicit sample.
    /// - Dependencies: visibleAnchor, viewportTracker, viewportSample.
    package func viewportReceipt(stamp: Stamp, presentedIDs: [String]) -> PassiveEagerViewportReceipt? {
        let current = viewportSample()
        _ = viewportTracker.observe(current)
        guard let sample = current, let anchor = visibleAnchor(stamp: stamp, presentedIDs: presentedIDs),
              sample.attachmentID == anchor.attachment else { return nil }
        return .init(stamp: stamp, visibleIDs: anchor.visibleIDs, isAtPhysicalBottom: anchor.isAtPhysicalBottom,
                     isScrollable: anchor.isScrollable, attachmentID: anchor.attachment,
                     interactionID: anchor.interaction, viewportEpoch: viewportTracker.epoch)
    }

    /// - Input: actual current local attachment. - Output: exact native scroll mapping, or nil.
    /// - What: geometry-verified local mapping only; never a global selected window.
    /// - Dependencies: nativeGeometry and weak attachment.
    package func currentPrependMapping() -> ChatScrollPrependMapping? {
        guard let attachment, let scroll = attachment.scroll, let window = attachment.window,
              scroll.window === window, nativeGeometry() != nil else { return nil }
        return ChatScrollPrependMapping(scrollView: scroll)
    }

    /// - Input: current attachment. - Output: scalar viewport geometry, or nil for a hidden/invalid window.
    /// - What: does not consult row frames or global window state. - Dependencies: nativeGeometry, NSWindow.
    private func viewportSample() -> PassiveEagerViewportTracker.Sample? {
        guard let attachment, !attachment.closing, let window = attachment.window,
              window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible),
              let screen = window.screen, window.frame.intersects(screen.frame),
              let geometry = nativeGeometry() else { return nil }
        return .init(attachmentID: attachment.token, originX: geometry.markerOriginX,
                     originY: geometry.markerOriginY, markerSize: geometry.markerSize, visibleX: geometry.visibleX,
                     offsetY: geometry.offsetY, maxOffsetY: geometry.maxOffsetY, viewport: geometry.viewport,
                     scale: geometry.scale, atBottom: geometry.atBottom)
    }

    /// - Input: native attachment token. - Output: no value.
    /// - What: invalidates only the matching attachment. - Dependencies: invalidateFrames.
    package func detach(token: UUID) {
        guard attachment?.token == token else { return }
        invalidateFrames()
        attachment = nil
        nativeViewportWake = nil
        _ = viewportTracker.observe(nil)
    }

    /// - Input: current interaction and pending state. - Output: no value.
    /// - What: cancels reader/nav/source receipt without moving the clip. - Dependencies: UUID.
    package func cancel() {
        interaction = UUID()
        pending = nil
    }

    /// - Input: current batch and pending state. - Output: no value.
    /// - What: clears stored frame authority and pending correction. - Dependencies: cancel.
    package func invalidateFrames() {
        cancel()
        batch = nil
    }

    /// - Input: exact token for a local native bounds-change notification.
    /// - Output: no value; cancels a one-pixel move in the unchanged old layout.
    /// - What: fences movement before publication; phase/key/wheel cancellation independently covers changing layout.
    /// - Dependencies: nativeGeometry, NativeGeometry.sameLayout, cancel.
    package func noteNativeBoundsChanged(token: UUID) {
        guard let pending, pending.anchor.attachment == token,
              let current = nativeGeometry(),
              pending.anchor.geometry.sameLayout(as: current) else { return }
        if abs(current.offsetY - pending.anchor.geometry.offsetY) >= current.pixel {
            cancel()
        }
    }

    /// - Input: current invalid publication state. - Output: false.
    /// - What: invalidates all frame authority on rejection. - Dependencies: invalidateFrames.
    private func rejectPacket() -> Bool {
        invalidateFrames()
        return false
    }

    /// - Input: only the exact row packets produced by this layout publication.
    /// - Output: true if the packet is coherent across the whole eager window.
    /// - What: reject duplicates/mixed/missing IDs, impossible coordinates or
    ///   wrong owner/attachment. O(rows) only on frame publication, not scroll.
    /// - Dependencies: matches, nativeGeometry, Batch.
    package func publishFrames(_ packets: [PassiveEagerAnchorFramePacket], stamp: Stamp,
                               presentedIDs: [String]) -> Bool {
        guard let attachment, matches(stamp, attachment: attachment),
              let geometry = nativeGeometry(),
              !presentedIDs.isEmpty, Set(presentedIDs).count == presentedIDs.count,
              packets.count == presentedIDs.count + 1 else {
            return rejectPacket()
        }
        // Preferences can reach the presenter before AppKit lays out the
        // new marker/document. A coherent old native layout is not sufficient:
        // require the extent stamped by this exact SwiftUI frame batch.
        let extents = packets.filter { $0.kind == .contentExtent }
        guard extents.count == 1, let extent = extents.first, extent.stamp == stamp,
              positive(extent.rect), extent.rect.origin == .zero,
              abs(extent.rect.width - geometry.markerSize.width) < geometry.pixel,
              abs(extent.rect.height - geometry.markerSize.height) < geometry.pixel else {
            return rejectPacket()
        }
        let expected = Set(presentedIDs)
        var frames: [String: CGRect] = [:]
        for packet in packets where packet.kind == .row {
            let rect = packet.rect
            guard packet.stamp == stamp, expected.contains(packet.rowID),
                  positive(rect), rect.minX >= -geometry.pixel, rect.minY >= -geometry.pixel,
                  rect.maxX <= geometry.markerSize.width + geometry.pixel,
                  rect.maxY <= geometry.markerSize.height + geometry.pixel,
                  frames.updateValue(rect, forKey: packet.rowID) == nil else {
                return rejectPacket()
            }
        }
        guard frames.count == expected.count else { return rejectPacket() }
        var lastY = -CGFloat.infinity
        for id in presentedIDs {
            guard let frame = frames[id], frame.minY >= lastY else { return rejectPacket() }
            lastY = frame.minY
        }
        batch = Batch(stamp: stamp, ids: presentedIDs, frames: frames,
                      attachment: attachment.token, geometry: geometry)
        return true
    }

    /// - Input: exact publication and current native viewport.
    /// - Output: first actually intersecting eager row and signed displacement.
    /// - What: selects only fresh coherent frames of the local document.
    /// - Dependencies: Batch, nativeGeometry, Anchor.
    package func visibleAnchor(stamp: Stamp, presentedIDs: [String]) -> Anchor? {
        guard let batch, batch.stamp == stamp, batch.ids == presentedIDs,
              let attachment, attachment.token == batch.attachment,
              matches(stamp, attachment: attachment),
              let current = nativeGeometry(), batch.geometry.sameLayout(as: current) else { return nil }
        let viewport = CGRect(x: current.visibleX, y: current.offsetY,
                              width: current.viewport.width, height: current.viewport.height)
        var visible = Set<String>()
        var first: (id: String, y: CGFloat)?
        for id in batch.ids {
            guard let frame = batch.frames[id] else { return nil }
            let row = frame.offsetBy(dx: current.markerOriginX, dy: current.markerOriginY)
            guard positive(row.intersection(viewport)) else { continue }
            visible.insert(id)
            if let previous = first {
                if row.minY < previous.y { first = (id, row.minY) }
            } else {
                first = (id, row.minY)
            }
        }
        guard let first else { return nil }
        return Anchor(rowID: first.id, visibleIDs: visible, isAtPhysicalBottom: current.atBottom,
                      stamp: stamp, viewportY: first.y - current.offsetY, geometry: current,
                      interaction: interaction, attachment: attachment.token)
    }

    /// - Input: exact publication stamp and IDs. - Output: fresh visible IDs, or nil.
    /// - What: uses only the local measured anchor. - Dependencies: visibleAnchor.
    package func visibleIDs(stamp: Stamp, presentedIDs: [String]) -> Set<String>? {
        visibleAnchor(stamp: stamp, presentedIDs: presentedIDs)?.visibleIDs
    }

    /// - Input: exact old local anchor and the next expected publication only.
    /// - Output: true if a one-shot passive reveal correction is armed.
    /// - What: revalidate current physical reading before caller publishes;
    ///   bottom permission is explicit and only follows a confirmed old tail.
    /// - Dependencies: visibleAnchor, Pending.
    package func arm(_ anchor: Anchor, newStamp: Stamp, expectedPresentedIDs: [String],
                     allowBottom: Bool = false) -> Bool {
        guard pending == nil, let batch,
              visibleAnchor(stamp: anchor.stamp, presentedIDs: batch.ids) == anchor,
              newStamp.owner == anchor.stamp.owner, newStamp.projectRoot == anchor.stamp.projectRoot,
              newStamp.revision != anchor.stamp.revision,
              expectedPresentedIDs.contains(anchor.rowID),
              Set(expectedPresentedIDs).count == expectedPresentedIDs.count,
              allowBottom == anchor.isAtPhysicalBottom else { return false }
        // The safe structural mutations are contiguous prefix add/remove,
        // not arbitrary reorder or removal of a row inside the reading window.
        let isPrepend = expectedPresentedIDs.count > batch.ids.count
            && expectedPresentedIDs.suffix(batch.ids.count).elementsEqual(batch.ids)
        let isTrim = expectedPresentedIDs.count < batch.ids.count
            && batch.ids.suffix(expectedPresentedIDs.count).elementsEqual(expectedPresentedIDs)
        // Explicit reveal from the real bottom is valid too. It restores the
        // old row displacement, rather than following unrelated new tail
        // growth. Only removal of an invisible prefix may pin the old tail.
        guard isPrepend || (isTrim && allowBottom && anchor.visibleIDs.isSubset(of: Set(expectedPresentedIDs))) else {
            return false
        }
        pending = Pending(anchor: anchor, stamp: newStamp, ids: expectedPresentedIDs, pinBottom: isTrim)
        return true
    }

    /// - Input: the exact next publication, immediately before changing UI IDs.
    /// - Output: whether the original native anchor is still valid and armed.
    /// - What: veto a shortened feed itself (not just later correction) when
    ///   the reader has moved. Caller commits synchronously after this check.
    /// - Dependencies: visibleAnchor, Pending, cancel.
    package func mayPublishArmed(newStamp: Stamp, expectedPresentedIDs: [String]) -> Bool {
        guard let pending, pending.stamp == newStamp, pending.ids == expectedPresentedIDs else { return false }
        guard let batch, pending.anchor.interaction == interaction,
              visibleAnchor(stamp: pending.anchor.stamp, presentedIDs: batch.ids) == pending.anchor else {
            cancel()
            return false
        }
        return true
    }

    /// - Input: the newly published coherent frame batch and live local clip.
    /// - Output: true if the one-shot correction landed within a physical pixel.
    /// - What: preserve row-relative displacement, not total height; never
    ///   grant implicit tail follow for a reader. Any subsequent correction
    ///   requires a separately captured/armed receipt.
    /// - Dependencies: NativeGeometry, Pending, NSClipView.scroll.
    package func completeIfPublished() -> Bool {
        guard let pending, let batch else { return false }
        // A preference callback for the still-old layout is not publication.
        guard batch.stamp == pending.stamp, batch.ids == pending.ids else { return false }
        self.pending = nil
        guard interaction == pending.anchor.interaction,
              let attachment, attachment.token == pending.anchor.attachment,
              batch.attachment == attachment.token, matches(batch.stamp, attachment: attachment),
              let current = nativeGeometry(), batch.geometry.sameLayout(as: current),
              current.viewport == pending.anchor.geometry.viewport,
              current.scale == pending.anchor.geometry.scale,
              let frame = batch.frames[pending.anchor.rowID],
              let scroll = attachment.scroll, let clip = attachment.clip,
              let doc = attachment.document, doc.isFlipped == clip.isFlipped else { return false }
        let rowTarget = current.markerOriginY + frame.minY - pending.anchor.viewportY
        let desired = pending.pinBottom ? current.maxOffsetY : rowTarget
        guard desired.isFinite else { return false }
        // Native fractional rounding may place an old true-bottom anchor just
        // outside the exact clip range. Clamp only a subpixel difference, and
        // only when the reader was already physically at the old bottom.
        let target = pending.anchor.isAtPhysicalBottom && desired > current.maxOffsetY
            && desired - current.maxOffsetY < current.pixel ? current.maxOffsetY : desired
        guard target >= 0, target <= current.maxOffsetY,
              pending.anchor.isAtPhysicalBottom || current.maxOffsetY - target >= current.pixel else { return false }
        if abs(target - current.offsetY) >= current.pixel {
            let sign: CGFloat = doc.isFlipped ? 1 : -1
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x,
                                    y: clip.bounds.origin.y + sign * (target - current.offsetY)))
            scroll.reflectScrolledClipView(clip)
        }
        guard let landed = nativeGeometry() else { return false }
        return abs(landed.offsetY - target) < landed.pixel
    }

    /// - Input: publication stamp and current attachment. - Output: exact owner/scope match.
    /// - What: rejects foreign generation, scene, chat, or root. - Dependencies: Attachment, Lease.
    private func matches(_ stamp: Stamp, attachment: Attachment) -> Bool {
        guard let scope = attachment.lease.scope else { return false }
        return attachment.owner == stamp.owner && scope.sceneID == stamp.owner.windowID
            && attachment.owner.chatID.utf8.elementsEqual(stamp.owner.chatID.utf8)
            && scope.chatID.utf8.elementsEqual(stamp.owner.chatID.utf8)
            && scope.projectRoot.utf8.elementsEqual(stamp.projectRoot.utf8)
    }

    /// - Input: current weak native marker/clip/document/window references.
    /// - Output: calibrated local geometry, or nil on uncertainty.
    /// - What: verifies exact hierarchy, content proposal and physical scale.
    /// - Dependencies: NSView coordinate conversion, ChatScrollMath, positive.
    private func nativeGeometry() -> NativeGeometry? {
        guard let attachment, let ledger = attachment.ledger, ledger.activeLease == attachment.lease,
              let marker = attachment.marker, let scroll = attachment.scroll,
              let clip = attachment.clip, let doc = attachment.document, let window = attachment.window,
              let proposal = attachment.proposal, marker.window === window, scroll.window === window,
              marker.enclosingScrollView === scroll, scroll.contentView === clip, scroll.documentView === doc,
              marker.isDescendant(of: doc), !marker.isHiddenOrHasHiddenAncestor else { return nil }
        let markerRect = marker.convert(marker.bounds, to: doc)
        let viewRect = doc.convert(clip.bounds, from: clip)
        let bounds = doc.bounds
        let scale = window.backingScaleFactor
        guard positive(markerRect), positive(viewRect), positive(bounds),
              scale.isFinite, scale > 0, proposal.width.isFinite, proposal.height.isFinite,
              abs(markerRect.width - marker.bounds.width) < 0.001,
              abs(markerRect.height - marker.bounds.height) < 0.001,
              abs(markerRect.width - proposal.width) < 1 / scale,
              abs(markerRect.height - proposal.height) < 1 / scale,
              abs(viewRect.width - clip.bounds.width) < 0.001,
              abs(viewRect.height - clip.bounds.height) < 0.001,
              abs(doc.frame.width - bounds.width) < 0.001,
              abs(doc.frame.height - bounds.height) < 0.001 else { return nil }
        let originY = doc.isFlipped ? markerRect.minY - bounds.minY : bounds.maxY - markerRect.maxY
        let offsetY = doc.isFlipped ? viewRect.minY - bounds.minY : bounds.maxY - viewRect.maxY
        let maxOffset = ChatScrollMath.maxOffset(contentHeight: bounds.height, viewportHeight: viewRect.height)
        guard originY.isFinite, offsetY.isFinite, maxOffset.isFinite else { return nil }
        return NativeGeometry(markerOriginX: markerRect.minX - bounds.minX, markerOriginY: originY,
                              markerSize: markerRect.size, visibleX: viewRect.minX - bounds.minX,
                              offsetY: offsetY, viewport: viewRect.size, maxOffsetY: maxOffset, scale: scale)
    }

    /// - Input: a rectangle. - Output: true only for nonempty finite bounds.
    /// - What: rejects impossible frame evidence. - Dependencies: CGRect.
    private func positive(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0 && rect.minX.isFinite
            && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
    }
}
