import AppKit
import SwiftUI
import MyCoderServices

/// The last exact local native viewport of this panel. One visit only; no
/// row traversal, global scroll bridge, observable writes, or scroll command.
@MainActor
package final class PassiveChatRemountLedger {
    package struct Scope: Equatable, Sendable {
        package let sceneID: UUID
        package let chatID: String
        package let projectRoot: String

        package init?(sceneID: UUID?, chatID: String?, projectRoot: String) {
            guard let sceneID, let chatID, !chatID.isEmpty else { return nil }
            self.sceneID = sceneID
            self.chatID = chatID
            self.projectRoot = projectRoot
        }
    }

    package struct Lease: Equatable, Sendable {
        package let scope: Scope?
        package let displayGeneration: UUID
    }

    package struct Geometry: Equatable, Sendable {
        package let offsetY: CGFloat
        package let maxOffsetY: CGFloat
        package let backingScale: CGFloat
        package let isAtPhysicalBottom: Bool
    }

    package struct Receipt: Equatable, Sendable {
        package let lease: Lease
        package let geometry: Geometry
    }

    package init() {}

    private(set) package var activeLease: Lease?
    private(set) package var receipt: Receipt?
    private var lastVisit: Lease?
    var lazyNativeAttachment: PassiveLazyNativeAttachment?
    let lazyViewportAccounting = PassiveLazyViewportAccounting()

    /// Monotonic scalar geometry/visibility epoch of the actual lazy marker.
    package var lazyViewportEpoch: UInt64 { lazyViewportAccounting.epoch }

    /// - Input: passive scene/chat/root scope of a prospective scroll mount.
    /// - Output: whether an implicit opening tail is allowed.
    /// - What: a same-scope mount requires its previous exact native bottom;
    ///   an unknown previous or current scope fails closed. New known scope
    ///   keeps the existing initial placement policy.
    /// - Dependencies: Scope, Receipt.
    package func allowsInitialTail(for scope: Scope?) -> Bool {
        guard let scope else { return false }
        guard let lastVisit else { return true }
        guard let previous = lastVisit.scope else { return false }
        guard previous == scope else { return true }
        return receipt?.lease == lastVisit && receipt?.geometry.isAtPhysicalBottom == true
    }

    /// - Input: scope of one newly attached or re-bound document marker.
    /// - Output: unique generation for this marker, initially unmeasured.
    /// - What: invalidates an earlier generation before receiving callbacks.
    /// - Dependencies: UUID.
    package func claim(scope: Scope?) -> Lease {
        let lease = Lease(scope: scope, displayGeneration: UUID())
        activeLease = lease
        lazyNativeAttachment = nil
        lazyViewportAccounting.reset()
        lastVisit = lease
        receipt = nil
        return lease
    }

    /// - Input: exact still-current marker lease and its new local attachment.
    /// - Output: new unmeasured lease, or nil if the previous marker is stale.
    /// - What: a re-bound hierarchy cannot resurrect a superseded lease.
    /// - Dependencies: claim, Lease.
    package func rebind(lease: Lease, scope: Scope?) -> Lease? {
        guard activeLease == lease else { return nil }
        return claim(scope: scope)
    }

    /// - Input: exact native marker generation and its local geometry (or nil).
    /// - Output: no value; replaces only that generation's receipt.
    /// - What: nil invalidates uncertain geometry; stale callbacks do nothing.
    /// - Dependencies: Lease, Receipt.
    package func record(lease: Lease, geometry: Geometry?) {
        guard activeLease == lease else { return }
        receipt = lease.scope == nil ? nil : geometry.map { Receipt(lease: lease, geometry: $0) }
    }

    /// - Input: marker generation that is being detached.
    /// - Output: no value; retains the last verified scalar for the next mount.
    /// - What: ends only the exact live lease, never an overlapping new one.
    /// - Dependencies: Lease.
    package func end(lease: Lease) {
        guard activeLease == lease else { return }
        activeLease = nil
        lazyNativeAttachment = nil
        lazyViewportAccounting.reset()
    }
}

/// One transparent marker inside the native scroll document; it only reads
/// local clip geometry synchronously. No row markers or per-frame UI state.
@MainActor
package struct PassiveChatRemountMarker: NSViewRepresentable {
    private let ledger: PassiveChatRemountLedger
    private let scope: PassiveChatRemountLedger.Scope?
    private let revealController: PassiveEagerRevealAnchorController?
    private let revealOwner: ChatTurnDisplayPolicy.Owner?
    private let onViewportTransition: (() -> Void)?

    package init(ledger: PassiveChatRemountLedger, scope: PassiveChatRemountLedger.Scope?,
                 revealController: PassiveEagerRevealAnchorController? = nil,
                 revealOwner: ChatTurnDisplayPolicy.Owner? = nil,
                 onViewportTransition: (() -> Void)? = nil) {
        self.ledger = ledger
        self.scope = scope
        self.revealController = revealController
        self.revealOwner = revealOwner
        self.onViewportTransition = onViewportTransition
    }

    /// - Input: SwiftUI creation context and this immutable marker scope.
    /// - Output: one transparent native marker configured for the supplied ledger.
    /// - What: creates the local document observer without adding a row or hit target.
    /// - Dependencies: PassiveChatRemountNativeMarker.configure, PassiveChatRemountLedger.
    package func makeNSView(context: Context) -> NSView {
        let marker = PassiveChatRemountNativeMarker()
        marker.configure(ledger: ledger, scope: scope, revealController: revealController,
                         revealOwner: revealOwner, onViewportTransition: onViewportTransition)
        return marker
    }

    /// - Input: the existing native marker and current SwiftUI context.
    /// - Output: no value; reconfigures only the matching marker type.
    /// - What: updates its exact scope and optional reveal controller.
    /// - Dependencies: PassiveChatRemountNativeMarker.configure.
    package func updateNSView(_ view: NSView, context: Context) {
        (view as? PassiveChatRemountNativeMarker)?.configure(ledger: ledger, scope: scope, revealController: revealController,
                                     revealOwner: revealOwner, onViewportTransition: onViewportTransition)
    }

    /// - Input: the native view being dismantled and its unused coordinator.
    /// - Output: no value; ends only the local marker attachment.
    /// - What: detaches owned notifications and preserves the final remount receipt.
    /// - Dependencies: PassiveChatRemountNativeMarker.detach.
    package static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? PassiveChatRemountNativeMarker)?.detach()
    }

    /// - Input: proposed content dimensions, native marker and SwiftUI context.
    /// - Output: exact positive finite size for the optional eager controller, otherwise nil.
    /// - What: records the proposed size to calibrate the later native layout.
    /// - Dependencies: ProposedViewSize, PassiveChatRemountNativeMarker.proposalSize.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard revealController != nil, let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let size = CGSize(width: width, height: height)
        (nsView as? PassiveChatRemountNativeMarker)?.proposalSize = size
        return size
    }

}
