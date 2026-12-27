import AppKit
import Foundation
import MyCoderServices

/// Exact passive lazy body; a retained row never inherits another visit's marker.
package struct PassiveLazyPrependStamp: Equatable, Sendable {
    package let owner: ChatTurnDisplayPolicy.Owner
    package let projectRoot: String
    package let hydrationVisitID: UUID
    package let sourceRevision: UUID
    package let revision: UUID

    package init(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String, hydrationVisitID: UUID,
                 sourceRevision: UUID, revision: UUID) {
        self.owner = owner
        self.projectRoot = projectRoot
        self.hydrationVisitID = hydrationVisitID
        self.sourceRevision = sourceRevision
        self.revision = revision
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.owner.chatID.utf8.elementsEqual(rhs.owner.chatID.utf8)
            && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
            && lhs.hydrationVisitID == rhs.hydrationVisitID
            && lhs.sourceRevision == rhs.sourceRevision && lhs.revision == rhs.revision
    }
}

/// Immutable actual native row and viewport receipt; no strong native references.
package struct PassiveLazyNativeRowSample: Equatable, Sendable {
    package let stamp: PassiveLazyPrependStamp
    package let rowID: String
    package let viewportY: CGFloat
    package let rowHeight: CGFloat
    package let offsetY: CGFloat
    package let maxOffsetY: CGFloat
    package let viewportHeight: CGFloat
    package let scale: CGFloat
    package let lease: PassiveChatRemountLedger.Lease
    package let mapping: ChatScrollPrependMapping
    package let markerID: UUID

    package var isAtPhysicalBottom: Bool {
        ChatScrollLogic.isAtPhysicalBottom(offsetY: offsetY, maxOffsetY: maxOffsetY, backingScale: scale)
    }
}

/// Fresh owner-local lazy viewport observation with some visible onscreen
/// window region. Positive row/clip intersections do not prove unobscured
/// desktop pixels; an absent lazy marker never proves invisibility.
/// No idle or eviction authorization.
package struct PassiveLazyViewportReceipt: Equatable, Sendable {
    package let stamp: PassiveLazyPrependStamp
    package let lease: PassiveChatRemountLedger.Lease
    package let mapping: ChatScrollPrependMapping
    package let viewportEpoch: UInt64
    package let observedVisibleIDs: Set<Data>
    package let isAtPhysicalBottom: Bool
    package let isScrollable: Bool
}

/// A missing marker is distinguished from invalid ownership/geometry only for
/// retaining old positive encounter facts. It cannot arm or release anything.
@MainActor
enum PassiveLazyIdleViewportRead {
    case observed(PassiveLazyViewportReceipt)
    case noRows(lease: PassiveChatRemountLedger.Lease, mapping: ChatScrollPrependMapping)
    case invalid

    struct Marker {
        let stamp: PassiveLazyPrependStamp
        let rowID: String
        let view: NSView
    }

    /// - Input: current live registrations and independently measured visible scalar geometry.
    /// - Output: true only when all live markers are coherent known offscreen rows (or none exist).
    /// - What: duplicate, foreign, hidden, ambiguous or transformed live rows are not a gap.
    /// - Dependencies: exact native document/clip and positive geometry; caller rechecks the epoch.
    static func hasExactEmptyIntersection(_ markers: [Marker], stamp: PassiveLazyPrependStamp,
                                          allowed: Set<Data>, scroll: NSScrollView,
                                          sample: PassiveLazyViewportSample) -> Bool {
        guard sample.isWindowVisibleOnScreen, let window = scroll.window, let document = scroll.documentView,
              ChatScrollPrependMapping(scrollView: scroll) == sample.mapping,
              scroll.contentView.bounds == sample.clipBounds else { return false }
        var seen = Set<Data>()
        for marker in markers {
            let id = Data(marker.rowID.utf8), view = marker.view
            guard marker.stamp == stamp, allowed.contains(id), seen.insert(id).inserted,
                  view.window === window, view.enclosingScrollView === scroll, view.isDescendant(of: document),
                  !view.isHiddenOrHasHiddenAncestor else { return false }
            let box = view.convert(view.bounds, to: scroll.contentView)
            guard positive(box), positive(view.bounds),
                  abs(box.height - view.bounds.height) < 0.001, abs(box.width - view.bounds.width) < 0.001,
                  !positive(box.intersection(sample.clipBounds)) else { return false }
        }
        return true
    }

    /// - Input: actual native rectangle. - Output: true for a finite positive area.
    /// - What: unknown geometry cannot prove an empty intersection. - Dependencies: CGRect.
    private static func positive(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0
            && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
    }
}
