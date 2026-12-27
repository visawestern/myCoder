import AppKit
import Foundation
import SwiftUI
import MyCoderServices

/// Weak registrations from actual materialized lazy rows alone. No per-scroll
/// traversal, published state, timeline, model payload or native view ownership.
@MainActor
package final class PassiveLazyRowRegistry {
    let ownedText = PassiveLazyOwnedTextPublication()
    let inlineText = PassiveInlineNativeTextMembership()
    private final class Entry {
        weak var view: NSView?
        let stamp: PassiveLazyPrependStamp
        let rowID: String
        let markerID: UUID

        init(view: NSView, stamp: PassiveLazyPrependStamp, rowID: String, markerID: UUID) {
            self.view = view
            self.stamp = stamp
            self.rowID = rowID
            self.markerID = markerID
        }
    }

    private struct Observation {
        let token: UUID
        let stamp: PassiveLazyPrependStamp
        let rowID: String?
        let onChange: @MainActor () -> Void
        var remainingSignals = 8
    }

    private static let maximumMarkers = 512
    private var observation: Observation?
    private var pendingObservation: UUID?
    private var entries: [UUID: Entry] = [:]
    private var overflowed = false
    private(set) package var stamp: PassiveLazyPrependStamp?

    package init() {}

    /// - Input: actual new passive lazy body. - Output: clear superseded weak registrations.
    /// - What: old callbacks cannot revive superseded authority. - Dependencies: exact stamp.
    package func enter(stamp next: PassiveLazyPrependStamp?) {
        guard stamp != next else { return }
        stamp = next
        entries.removeAll(keepingCapacity: false)
        overflowed = false
        observation = nil
        pendingObservation = nil
    }

    /// - Input: current body and exact target row; a local pending-page callback.
    /// - Output: bounded observation token, or nil for mismatched authority.
    /// - What: no signal work until explicitly requested, at most one queued callback.
    /// - Dependencies: exact body, byte-exact row and main queue.
    @discardableResult
    package func observe(stamp: PassiveLazyPrependStamp, rowID: String,
                         onChange: @escaping @MainActor () -> Void) -> UUID? {
        guard self.stamp == stamp, !overflowed, !rowID.isEmpty else { return nil }
        let token = UUID()
        observation = Observation(token: token, stamp: stamp, rowID: rowID, onChange: onChange)
        pendingObservation = nil
        signalObservation(stamp: stamp, rowID: rowID)
        return token
    }

    /// - Input: exact current body plus one explicit navigation acknowledgement callback.
    /// - Output: bounded observer, never a claim that its target is visible.
    /// - What: one coalesced wake from actual local materialized markers only while requested.
    /// - Dependencies: exact stamp and existing eight-signal budget.
    package func observeCurrentBody(stamp: PassiveLazyPrependStamp,
                                    onChange: @escaping @MainActor () -> Void) -> UUID? {
        guard self.stamp == stamp, !overflowed else { return nil }
        let token = UUID()
        observation = Observation(token: token, stamp: stamp, rowID: nil, onChange: onChange)
        pendingObservation = nil
        signalObservation(stamp: stamp, rowID: "")
        return token
    }

    package var isObservationVacant: Bool { observation == nil }

    /// - Input: exact current body and one independent passive publisher.
    /// - Output: observation token only when no other consumer owns the registry slot.
    /// - What: an inline preview must not replace a pending normal/resident page observer.
    /// - Dependencies: same immutable stamp and bounded existing signal budget.
    package func observeCurrentBodyIfVacant(stamp: PassiveLazyPrependStamp,
                                             onChange: @escaping @MainActor () -> Void) -> UUID? {
        guard isObservationVacant else { return nil }
        return observeCurrentBody(stamp: stamp, onChange: onChange)
    }

    /// - Input: exact pending observer token. - Output: revoke only that callback.
    /// - What: an old callback cannot revoke a newer page. - Dependencies: UUID.
    package func clearObservation(_ token: UUID) {
        guard observation?.token == token else { return }
        observation = nil
        pendingObservation = nil
    }

    /// - Input: actual target registration or native layout.
    /// - Output: one bounded deferred callback, fenced by exact target/body/token.
    /// - What: never scan rows, publish UI or loop during ordinary idle layout.
    /// - Dependencies: main queue and exact pending observer.
    private func signalObservation(stamp: PassiveLazyPrependStamp, rowID: String) {
        guard let current = observation, current.stamp == stamp,
              current.rowID.map({ $0.utf8.elementsEqual(rowID.utf8) }) != false, current.remainingSignals > 0,
              pendingObservation == nil else { return }
        let token = current.token
        pendingObservation = token
        DispatchQueue.main.async { [weak self] in
            guard let self, var current = self.observation, current.token == token,
                  self.pendingObservation == token, self.stamp == current.stamp,
                  current.remainingSignals > 0 else { return }
            self.pendingObservation = nil
            current.remainingSignals -= 1
            self.observation = current
            current.onChange()
        }
    }

    /// - Input: native lazy row marker's exact immutable identity.
    /// - Output: one weak bounded registration, or no authority.
    /// - What: never replace another still-materialized same-ID marker by dictionary alias.
    /// - Dependencies: exact body stamp, unique marker token.
    fileprivate func register(view: NSView, stamp: PassiveLazyPrependStamp, rowID: String, markerID: UUID) {
        guard self.stamp == stamp, !overflowed, !rowID.isEmpty,
              rowID.utf8.count <= 1_024, !rowID.utf8.contains(0), view.window != nil else { return }
        if entries[markerID]?.view === view {
            signalObservation(stamp: stamp, rowID: rowID)
            return
        }
        if entries.count >= Self.maximumMarkers {
            entries = entries.filter { $0.value.view != nil }
        }
        guard entries.count < Self.maximumMarkers else {
            overflowed = true
            return
        }
        entries[markerID] = Entry(view: view, stamp: stamp, rowID: rowID, markerID: markerID)
        signalObservation(stamp: stamp, rowID: rowID)
    }

    /// - Input: exact native marker teardown. - Output: remove only its weak registration.
    /// - What: late teardown cannot remove any newer mount.
    /// - Dependencies: exact marker token and view identity.
    fileprivate func unregister(view: NSView, markerID: UUID) {
        if entries[markerID]?.view === view { entries.removeValue(forKey: markerID) }
    }

    /// - Input: actual current body and its native document marker ledger.
    /// - Output: topmost positively intersecting realized native row, or nil.
    /// - What: no inference about absent lazy rows; scan only bounded weak registrations on demand.
    /// - Dependencies: exact native remount lease and actual row conversion.
    package func visibleAnchor(stamp: PassiveLazyPrependStamp,
                               ledger: PassiveChatRemountLedger) -> PassiveLazyNativeRowSample? {
        guard self.stamp == stamp, !overflowed, let lease = currentLease(stamp: stamp, ledger: ledger),
              let scroll = ledger.currentLazyNativeScroll(lease: lease) else { return nil }
        var seen = Set<Data>()
        var chosen: PassiveLazyNativeRowSample?
        for entry in entries.values {
            guard let sample = nativeSample(entry, stamp: stamp, lease: lease, scroll: scroll) else { continue }
            guard seen.insert(Data(sample.rowID.utf8)).inserted else { return nil }
            if chosen == nil || sample.viewportY < (chosen?.viewportY ?? .infinity) { chosen = sample }
        }
        return chosen
    }

    /// - Input: exact row's ID, current body and document ledger.
    /// - Output: one physically intersecting native marker receipt, or nil.
    /// - What: reject duplicate, unmaterialized, offscreen or stale row.
    /// - Dependencies: bounded weak native registry.
    package func sample(rowID: String, stamp: PassiveLazyPrependStamp,
                        ledger: PassiveChatRemountLedger) -> PassiveLazyNativeRowSample? {
        guard self.stamp == stamp, !overflowed, let lease = currentLease(stamp: stamp, ledger: ledger),
              let scroll = ledger.currentLazyNativeScroll(lease: lease) else { return nil }
        let matching = entries.values.filter { $0.view != nil && $0.rowID.utf8.elementsEqual(rowID.utf8) }
        guard matching.count == 1, let entry = matching.first else { return nil }
        return nativeSample(entry, stamp: stamp, lease: lease, scroll: scroll)
    }

    /// - Input: exact displayed body and local remount ledger. - Output: physical viewport and positive row IDs.
    /// - What: a visible window and stable epoch, not unobscured row pixels; missing markers never prove absence.
    /// - Dependencies: native mapping, bounded weak row registry, exact viewport epoch.
    package func observedViewportReceipt(stamp: PassiveLazyPrependStamp, presentedIDs: [String],
                                         ledger: PassiveChatRemountLedger) -> PassiveLazyViewportReceipt? {
        guard case .observed(let receipt) = idleViewportRead(stamp: stamp, presentedIDs: presentedIDs,
                                                            ledger: ledger, classifyNoRows: false) else { return nil }
        return receipt
    }

    /// - Input: exact native body. - Output: positive receipt, classified marker gap, or denial.
    /// - What: no gap is viewport authority. - Dependencies: local native scalar epoch and row registry.
    func idleViewportRead(stamp: PassiveLazyPrependStamp, presentedIDs: [String],
                          ledger: PassiveChatRemountLedger, classifyNoRows: Bool = true) -> PassiveLazyIdleViewportRead {
        guard self.stamp == stamp, !overflowed, !presentedIDs.isEmpty,
              Set(presentedIDs).count == presentedIDs.count, presentedIDs.allSatisfy({ !$0.isEmpty }),
              let lease = currentLease(stamp: stamp, ledger: ledger), let current = ledger.currentLazyViewport(lease: lease),
              current.sample.isWindowVisibleOnScreen, let scroll = ledger.currentLazyNativeScroll(lease: lease) else { return .invalid }
        let allowed = Set(presentedIDs.map { Data($0.utf8) })
        var observed = Set<Data>()
        for entry in entries.values {
            guard let row = nativeSample(entry, stamp: stamp, lease: lease, scroll: scroll) else { continue }
            let id = Data(row.rowID.utf8)
            guard allowed.contains(id), observed.insert(id).inserted,
                  row.mapping == current.sample.mapping, row.offsetY == current.sample.offsetY,
                  row.maxOffsetY == current.sample.maxOffsetY, row.scale == current.sample.scale,
                  row.viewportHeight == current.sample.clipBounds.height else { return .invalid }
        }
        let gap = observed.isEmpty && classifyNoRows && PassiveLazyIdleViewportRead.hasExactEmptyIntersection(
            entries.values.compactMap { entry in entry.view.map { .init(stamp: entry.stamp, rowID: entry.rowID, view: $0) } },
            stamp: stamp, allowed: allowed, scroll: scroll, sample: current.sample)
        guard let checked = ledger.currentLazyViewport(lease: lease), checked.epoch == current.epoch,
              checked.sample == current.sample else { return .invalid }
        guard !observed.isEmpty else { return gap ? .noRows(lease: lease, mapping: current.sample.mapping) : .invalid }
        return .observed(.init(stamp: stamp, lease: lease, mapping: current.sample.mapping, viewportEpoch: current.epoch,
                     observedVisibleIDs: observed, isAtPhysicalBottom: current.sample.isAtPhysicalBottom,
                     isScrollable: current.sample.isScrollable))
    }
    /// - Input: previous native capture, including its exact remount lease.
    /// - Output: whether its same weak native document is still current.
    /// - What: independent of old row materialization; necessary before rematerializing it.
    /// - Dependencies: current local native mapping and unique remount lease.
    package func isAttached(sample: PassiveLazyNativeRowSample, ledger: PassiveChatRemountLedger) -> Bool {
        ledger.activeLease == sample.lease && ledger.currentMapping(lease: sample.lease) == sample.mapping
    }

    /// - Input: exact actual current row receipt and caller-authorized absolute target.
    /// - Output: whether this exact local clip reached the requested offset.
    /// - What: no global scroll bridge; deny any intervening layout, owner or offset change.
    /// - Dependencies: fresh native row receipt and same document/clip.
    package func scroll(sample expected: PassiveLazyNativeRowSample, targetOffset: CGFloat,
                        ledger: PassiveChatRemountLedger) -> Bool {
        guard targetOffset.isFinite, targetOffset >= 0, targetOffset <= expected.maxOffsetY,
              let current = sample(rowID: expected.rowID, stamp: expected.stamp, ledger: ledger),
              current == expected, current.rowID.utf8.elementsEqual(expected.rowID.utf8),
              let scroll = ledger.currentLazyNativeScroll(lease: expected.lease),
              let document = scroll.documentView, document.isFlipped == scroll.contentView.isFlipped else { return false }
        let clip = scroll.contentView
        let delta = targetOffset - current.offsetY
        if abs(delta) >= 1 / current.scale {
            let sign: CGFloat = document.isFlipped ? 1 : -1
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * delta))
            scroll.reflectScrolledClipView(clip)
        }
        guard ledger.currentMapping(lease: expected.lease) == expected.mapping,
              let geometry = viewport(scroll: scroll) else { return false }
        return abs(geometry.offsetY - targetOffset) < 1 / current.scale
    }

    /// - Input: exact passive body. - Output: matching remount lease only.
    /// - What: match actual scene/chat/root bytes, not a global selected window.
    /// - Dependencies: native ledger's live lease.
    private func currentLease(stamp: PassiveLazyPrependStamp,
                              ledger: PassiveChatRemountLedger) -> PassiveChatRemountLedger.Lease? {
        guard let lease = ledger.activeLease, let scope = lease.scope,
              scope.sceneID == stamp.owner.windowID,
              scope.chatID.utf8.elementsEqual(stamp.owner.chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(stamp.projectRoot.utf8) else { return nil }
        return lease
    }

    private struct Viewport {
        let document: NSView
        let clip: NSClipView
        let window: NSWindow
        let offsetY: CGFloat
        let maxOffsetY: CGFloat
        let scale: CGFloat
    }

    /// - Input: actual local scroll hierarchy. - Output: normalized physical viewport or nil.
    /// - What: reject non-finite/transformed dimensions, never infer from preferences.
    /// - Dependencies: AppKit document coordinates and ChatScrollMath.
    private func viewport(scroll: NSScrollView) -> Viewport? {
        let clip = scroll.contentView
        guard let document = scroll.documentView, let window = scroll.window,
              clip.window === window, document.window === window else { return nil }
        let bounds = document.bounds
        let visible = document.convert(clip.bounds, from: clip)
        let scale = window.backingScaleFactor
        guard positive(bounds), positive(visible), positive(clip.bounds),
              abs(visible.height - clip.bounds.height) < 0.001,
              abs(visible.width - clip.bounds.width) < 0.001,
              abs(document.frame.height - bounds.height) < 0.001,
              scale.isFinite, scale > 0 else { return nil }
        let offset = document.isFlipped ? visible.minY - bounds.minY : bounds.maxY - visible.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: bounds.height, viewportHeight: visible.height)
        guard PassiveLazyViewportSample.admits(offset: offset, maximum: maximum, scale: scale,
                                               visible: visible, bounds: bounds) else { return nil }
        return Viewport(document: document, clip: clip, window: window, offsetY: offset, maxOffsetY: maximum, scale: scale)
    }

    /// - Input: one weak actual row in current body/local attachment.
    /// - Output: genuine visible geometry with native signed viewport offset.
    /// - What: no content-space estimate, no assumption about nonmaterialized siblings.
    /// - Dependencies: AppKit conversion and exact remount mapping.
    private func nativeSample(_ entry: Entry, stamp: PassiveLazyPrependStamp,
                              lease: PassiveChatRemountLedger.Lease,
                              scroll: NSScrollView) -> PassiveLazyNativeRowSample? {
        guard entry.stamp == stamp, let row = entry.view, let geometry = viewport(scroll: scroll),
              row.window === geometry.window, row.enclosingScrollView === scroll,
              row.isDescendant(of: geometry.document), !row.isHiddenOrHasHiddenAncestor,
              let mapping = ChatScrollPrependMapping(scrollView: scroll), mapping.window != nil else { return nil }
        let box = row.convert(row.bounds, to: geometry.clip)
        let overlap = box.intersection(geometry.clip.bounds)
        guard positive(box), positive(overlap), positive(row.bounds),
              abs(box.height - row.bounds.height) < 0.001,
              abs(box.width - row.bounds.width) < 0.001 else { return nil }
        let y = geometry.clip.isFlipped ? box.minY - geometry.clip.bounds.minY
            : geometry.clip.bounds.maxY - box.maxY
        guard y.isFinite else { return nil }
        return .init(stamp: stamp, rowID: entry.rowID, viewportY: y, rowHeight: box.height,
                     offsetY: geometry.offsetY, maxOffsetY: geometry.maxOffsetY,
                     viewportHeight: geometry.clip.bounds.height, scale: geometry.scale,
                     lease: lease, mapping: mapping, markerID: entry.markerID)
    }

    /// - Input: native geometry rectangle. - Output: positive finite dimensions.
    /// - What: reject detached/invalid layout. - Dependencies: CGRect.
    private func positive(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0
            && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
    }
}

@MainActor
package struct PassiveLazyRowMarker: NSViewRepresentable {
    private let registry: PassiveLazyRowRegistry
    private let stamp: PassiveLazyPrependStamp
    private let rowID: String

    package init(registry: PassiveLazyRowRegistry, stamp: PassiveLazyPrependStamp, rowID: String) {
        self.registry = registry
        self.stamp = stamp
        self.rowID = rowID
    }

    /// - Input: SwiftUI native creation. - Output: transparent row marker.
    /// - What: only lazy materialized rows create this view.
    /// - Dependencies: Marker configuration.
    package func makeNSView(context: Context) -> NSView {
        let marker = Marker()
        marker.configure(registry: registry, stamp: stamp, rowID: rowID)
        return marker
    }

    /// - Input: current exact row body. - Output: current marker token.
    /// - What: recycled lazy rows cannot retain former ownership.
    /// - Dependencies: Marker.configure.
    package func updateNSView(_ view: NSView, context: Context) {
        (view as? Marker)?.configure(registry: registry, stamp: stamp, rowID: rowID)
    }

    /// - Input: marker teardown. - Output: remove exact weak registration.
    /// - What: no other row or scene is touched. - Dependencies: Marker.detach.
    package static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? Marker)?.detach()
    }

    /// - Input: row background's actual proposed size.
    /// - Output: same positive size, never additional layout.
    /// - What: full marker extent for actual native row measurement.
    /// - Dependencies: SwiftUI proposed size.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private final class Marker: NSView {
        private weak var registry: PassiveLazyRowRegistry?
        private var stamp: PassiveLazyPrependStamp?
        private var rowID: String?
        private var markerID = UUID()

        /// - Input: point supplied by AppKit hit testing.
        /// - Output: nil, the marker never handles input.
        /// - What: leave the row and scroll interaction untouched.
        /// - Dependencies: AppKit hit-test contract.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// - Input: current lazy row's immutable body identity.
        /// - Output: one exact weak registration.
        /// - What: old marker ownership revoked on reconfiguration.
        /// - Dependencies: registry, exact row bytes.
        func configure(registry next: PassiveLazyRowRegistry, stamp nextStamp: PassiveLazyPrependStamp,
                       rowID nextID: String) {
            if registry !== next || stamp != nextStamp || rowID?.utf8.elementsEqual(nextID.utf8) != true {
                detach()
                registry = next
                stamp = nextStamp
                rowID = nextID
                markerID = UUID()
            }
            refresh()
        }

        /// - Input: actual native hierarchy change.
        /// - Output: refreshed weak marker registration.
        /// - What: drop detached ownership or register the current row.
        /// - Dependencies: AppKit lifecycle and refresh.
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            refresh()
        }

        /// - Input: actual native window attachment change.
        /// - Output: refreshed weak marker registration.
        /// - What: preserve current exact window ownership.
        /// - Dependencies: AppKit lifecycle and refresh.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refresh()
        }

        /// - Input: native layout of the realized row.
        /// - Output: refreshed marker geometry registration.
        /// - What: update only the current local weak marker.
        /// - Dependencies: AppKit layout and refresh.
        override func layout() {
            super.layout()
            refresh()
        }

        /// - Input: current native marker. - Output: actual attachment registration or removal.
        /// - What: no viewport scan or SwiftUI publication.
        /// - Dependencies: exact marker token and original registry.
        private func refresh() {
            guard let registry, let stamp, let rowID else { return }
            guard window != nil, superview != nil, enclosingScrollView != nil else {
                registry.unregister(view: self, markerID: markerID)
                return
            }
            registry.register(view: self, stamp: stamp, rowID: rowID, markerID: markerID)
        }

        /// - Input: exact current marker. - Output: remove only its prior weak row registration.
        /// - What: safe to repeat; no native scroll or owner side effects.
        /// - Dependencies: registry.unregister.
        func detach() {
            registry?.unregister(view: self, markerID: markerID)
            registry = nil
            stamp = nil
            rowID = nil
        }
    }
}
