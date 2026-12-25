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
