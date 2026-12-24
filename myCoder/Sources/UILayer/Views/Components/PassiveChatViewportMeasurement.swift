import AppKit
import SwiftUI

/// One display's native geometry evidence. Does not scroll, observe the shared
/// bridge, schedule work, or authorize discarding anything.
@MainActor
package final class PassiveChatViewportMeasurement {
    package struct Snapshot: Equatable {
        package let owner: ChatTurnDisplayPolicy.Owner
        package let mountedRowIDs: Set<String>
        package let visibleRowIDs: Set<String>
        package let offsetY: CGFloat
        package let maxOffsetY: CGFloat
        package let backingScale: CGFloat
        package let isAtPhysicalBottom: Bool
    }

    package let owner: ChatTurnDisplayPolicy.Owner
    private static let markerLimit = 4096
    private var overflow = false
    private var markers: [ObjectIdentifier: WeakMarker] = [:]

    private final class WeakMarker {
        weak var view: NSView?
        let rowID: String?

        init(view: NSView, rowID: String?) {
            self.view = view
            self.rowID = rowID
        }
    }

    package init(owner: ChatTurnDisplayPolicy.Owner) {
        self.owner = owner
    }

    /// - Input: a native marker and its row ID (nil for the document marker).
    /// - Output: none.
    /// - What: registers weakly; an oversized display fails measurement closed.
    /// - Dependencies: ObjectIdentifier, WeakMarker.
    fileprivate func register(_ view: NSView, rowID: String?) {
        let key = ObjectIdentifier(view)
        if markers[key] == nil, markers.count >= Self.markerLimit {
            markers = markers.filter { $0.value.view != nil }
            if markers.count >= Self.markerLimit {
                overflow = true
                return
            }
        }
        markers[key] = WeakMarker(view: view, rowID: rowID)
    }

    /// - Input: the exact native marker leaving this display.
    /// - Output: none.
    /// - What: discards its weak receipt, without retaining any row view.
    /// - Dependencies: ObjectIdentifier.
    fileprivate func unregister(_ view: NSView) {
        markers.removeValue(forKey: ObjectIdentifier(view))
    }

    /// - Input: explicit display owner/generation at the sampling site.
    /// - Output: geometry of locally mounted rows, or nil when ambiguous.
    /// - What: reads one actual enclosing scroll view; no absence proves
    ///   an unmounted row or a cache receipt may be discarded.
    /// - Dependencies: NSView, NSScrollView, ChatScrollMath, ChatScrollLogic.
    package func snapshot(for expectedOwner: ChatTurnDisplayPolicy.Owner) -> Snapshot? {
        guard expectedOwner == owner, !overflow else { return nil }
        markers = markers.filter { $0.value.view != nil }
        let attached = markers.values.filter { $0.view?.window != nil }
        let anchors = attached.filter { $0.rowID == nil }
        guard anchors.count == 1, let anchor = anchors.first?.view,
              let scroll = anchor.enclosingScrollView, let window = scroll.window,
              anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor,
              let document = scroll.documentView, anchor.isDescendant(of: document),
              positiveArea(document.bounds), positiveArea(scroll.contentView.bounds) else { return nil }

        let clip = scroll.contentView
        let visibleDocumentRect = document.convert(clip.bounds, from: clip)
        guard positiveArea(visibleDocumentRect),
              abs(visibleDocumentRect.height - clip.bounds.height) < 0.001,
              abs(document.frame.height - document.bounds.height) < 0.001 else { return nil }

        // Normalize both native document coordinate orientations to increasing
        // offset toward the bottom. Reject scaled/unknown document geometry.
        let offset = document.isFlipped
            ? visibleDocumentRect.minY - document.bounds.minY
            : document.bounds.maxY - visibleDocumentRect.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: document.bounds.height,
                                               viewportHeight: visibleDocumentRect.height)
        let scale = window.backingScaleFactor
        guard offset.isFinite, maximum.isFinite, scale.isFinite, scale > 0 else { return nil }

        var mounted: Set<String> = []
        var visible: Set<String> = []
        for marker in attached {
            guard let rowID = marker.rowID else { continue }
            guard !rowID.isEmpty, let view = marker.view,
                  view.window === window, view.enclosingScrollView === scroll,
                  view.isDescendant(of: document), mounted.insert(rowID).inserted else { return nil }
            guard !view.isHiddenOrHasHiddenAncestor,
                  positiveArea(view.bounds.intersection(view.visibleRect)),
                  positiveArea(view.convert(view.bounds, to: clip).intersection(clip.bounds)) else { continue }
            visible.insert(rowID)
        }
        return Snapshot(owner: owner, mountedRowIDs: mounted, visibleRowIDs: visible,
                        offsetY: offset, maxOffsetY: maximum, backingScale: scale,
                        isAtPhysicalBottom: ChatScrollLogic.isAtPhysicalBottom(
                            offsetY: offset, maxOffsetY: maximum, backingScale: scale))
    }

    /// - Input: native rectangle.
    /// - Output: true only if finite and with nonzero area.
    /// - What: excludes pre-layout/empty/invalid geometry.
    /// - Dependencies: CGRect.
    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.minX.isFinite && rect.maxX.isFinite
            && rect.minY.isFinite && rect.maxY.isFinite
            && rect.width > 0 && rect.height > 0
    }
}

/// Transparent background marker. Place once inside the actual document with
/// rowID nil, and once behind each displayed row with its exact row ID.
/// This component is intentionally not installed in the ordinary chat yet.
@MainActor
package struct PassiveChatViewportMarker: NSViewRepresentable {
    private let measurement: PassiveChatViewportMeasurement
    private let rowID: String?

    package init(measurement: PassiveChatViewportMeasurement, rowID: String? = nil) {
        self.measurement = measurement
        self.rowID = rowID
    }

    /// - Input: SwiftUI representable context.
    /// - Output: a noninteractive native marker for the current owner.
    /// - What: creates and registers exactly this marker.
    /// - Dependencies: MarkerView, PassiveChatViewportMeasurement.
    package func makeNSView(context: Context) -> NSView {
        let view = MarkerView()
        view.configure(measurement, rowID: rowID)
        return view
    }

    /// - Input: existing marker and SwiftUI representable context.
    /// - Output: none.
    /// - What: refreshes local marker membership if identity changed.
    /// - Dependencies: MarkerView.configure.
    package func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? MarkerView)?.configure(measurement, rowID: rowID)
    }

    /// - Input: departing native marker and unused coordinator.
    /// - Output: none.
    /// - What: removes the weak measurement receipt when dismantled.
    /// - Dependencies: MarkerView.detach.
    package static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? MarkerView)?.detach()
    }

    /// - Input: proposed background size and representable context.
    /// - Output: finite proposed dimensions, or nil when not measured.
    /// - What: matches the existing background proposal without forcing layout.
    /// - Dependencies: ProposedViewSize, CGSize.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width >= 0, height >= 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private final class MarkerView: NSView {
        private weak var measurement: PassiveChatViewportMeasurement?
        private var rowID: String?

        /// - Input: local event point.
        /// - Output: nil; this marker is never an event target.
        /// - What: leaves the underlying row's interaction unchanged.
        /// - Dependencies: NSView.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// - Input: current scene-local measurement and row identity.
        /// - Output: none.
        /// - What: replaces a reused marker's old membership before recording new.
        /// - Dependencies: PassiveChatViewportMeasurement.
        func configure(_ newMeasurement: PassiveChatViewportMeasurement, rowID: String?) {
            guard measurement !== newMeasurement || self.rowID != rowID else { return }
            detach()
            measurement = newMeasurement
            self.rowID = rowID
            newMeasurement.register(self, rowID: rowID)
        }

        /// - Input: none; uses this marker's stored weak owner.
        /// - Output: none.
        /// - What: releases only the marker registration and its local identity.
        /// - Dependencies: PassiveChatViewportMeasurement.unregister.
        func detach() {
            measurement?.unregister(self)
            measurement = nil
            rowID = nil
        }
    }
}
