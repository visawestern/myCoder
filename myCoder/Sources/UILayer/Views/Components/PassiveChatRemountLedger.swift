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
    /// - Dependencies: Marker.configure, PassiveChatRemountLedger.
    package func makeNSView(context: Context) -> NSView {
        let marker = Marker()
        marker.configure(ledger: ledger, scope: scope, revealController: revealController,
                         revealOwner: revealOwner, onViewportTransition: onViewportTransition)
        return marker
    }

    /// - Input: the existing native marker and current SwiftUI context.
    /// - Output: no value; reconfigures only the matching marker type.
    /// - What: updates its exact scope and optional reveal controller.
    /// - Dependencies: Marker.configure.
    package func updateNSView(_ view: NSView, context: Context) {
        (view as? Marker)?.configure(ledger: ledger, scope: scope, revealController: revealController,
                                     revealOwner: revealOwner, onViewportTransition: onViewportTransition)
    }

    /// - Input: the native view being dismantled and its unused coordinator.
    /// - Output: no value; ends only the local marker attachment.
    /// - What: detaches owned notifications and preserves the final remount receipt.
    /// - Dependencies: Marker.detach.
    package static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? Marker)?.detach()
    }

    /// - Input: proposed content dimensions, native marker and SwiftUI context.
    /// - Output: exact positive finite size for the optional eager controller, otherwise nil.
    /// - What: records the proposed size to calibrate the later native layout.
    /// - Dependencies: ProposedViewSize, Marker.proposalSize.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard revealController != nil, let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let size = CGSize(width: width, height: height)
        (nsView as? Marker)?.proposalSize = size
        return size
    }

    private final class Marker: NSView {
        private weak var ledger: PassiveChatRemountLedger?
        private weak var revealController: PassiveEagerRevealAnchorController?
        private var revealOwner: ChatTurnDisplayPolicy.Owner?
        private var onViewportTransition: (() -> Void)?
        private let viewportWake = PassiveEagerViewportWake()
        var proposalSize: CGSize?
        private var scope: PassiveChatRemountLedger.Scope?
        private var lease: PassiveChatRemountLedger.Lease?
        private weak var scroll: NSScrollView?
        private weak var clip: NSClipView?
        private weak var document: NSView?
        private weak var attachedWindow: NSWindow?
        private var boundsToken: NSObjectProtocol?
        private var frameToken: NSObjectProtocol?
        private var clipFrameToken: NSObjectProtocol?
        private var attachmentToken: UUID?
        private var boundWindowIdentity: ObjectIdentifier?
        private var teardownCaptured = false

        /// - Input: an AppKit point in the marker.
        /// - Output: nil; the marker never captures a hit.
        /// - What: keeps scrolling and row interaction transparent.
        /// - Dependencies: NSView.hitTest.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// - Input: exact ledger, scope, optional controller and display owner.
        /// - Output: no value; preserves or renews only this owned attachment.
        /// - What: invalidates old controller/lease ownership before refreshing native geometry.
        /// - Dependencies: detach, stopNotifications, ledger claim/rebind, refresh.
        func configure(ledger newLedger: PassiveChatRemountLedger,
                       scope newScope: PassiveChatRemountLedger.Scope?,
                       revealController newController: PassiveEagerRevealAnchorController?,
                       revealOwner newOwner: ChatTurnDisplayPolicy.Owner?,
                       onViewportTransition newCallback: (() -> Void)?) {
            if ledger !== newLedger {
                detach()
                ledger = newLedger
                scope = newScope
                lease = newLedger.claim(scope: newScope)
            } else if scope != newScope {
                guard let previous = lease else { return }
                stopNotifications()
                lease = newLedger.rebind(lease: previous, scope: newScope)
                scope = newScope
                boundWindowIdentity = nil
                teardownCaptured = false
            }
            if revealController !== newController || revealOwner != newOwner {
                viewportWake.detach()
                if let attachmentToken { revealController?.detach(token: attachmentToken) }
                revealController = newController
                revealOwner = newOwner
            }
            onViewportTransition = newCallback
            refresh()
        }

        /// - Input: AppKit callback after the native superview changes.
        /// - Output: no value; refreshes local document observation.
        /// - What: re-evaluates the exact scroll/clip/document ancestry.
        /// - Dependencies: NSView, refresh.
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            refresh()
        }

        /// - Input: AppKit callback after the native window changes.
        /// - Output: no value; refreshes local attachment authority.
        /// - What: registers only if the marker belongs to the exact native window.
        /// - Dependencies: NSView, refresh.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refresh()
        }

        /// - Input: the impending native superview, possibly nil.
        /// - Output: no value; captures a final receipt on removal.
        /// - What: records/tears down before losing the old ancestry.
        /// - Dependencies: NSView, captureBeforeDetach.
        override func viewWillMove(toSuperview newSuperview: NSView?) {
            if newSuperview == nil { captureBeforeDetach() }
            super.viewWillMove(toSuperview: newSuperview)
        }

        /// - Input: the impending native window, possibly nil.
        /// - Output: no value; captures a final receipt on removal.
        /// - What: records/tears down before losing the old window identity.
        /// - Dependencies: NSView, captureBeforeDetach.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { captureBeforeDetach() }
            super.viewWillMove(toWindow: newWindow)
        }

        /// - Input: AppKit backing-property change callback.
        /// - Output: no value; refreshes the physical-pixel receipt.
        /// - What: rechecks local scale and geometry without global window state.
        /// - Dependencies: NSView, refresh.
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            refresh()
        }

        /// - Input: AppKit native layout callback.
        /// - Output: no value; refreshes the exact marker attachment after layout.
        /// - What: keeps the local proposal and actual native geometry aligned.
        /// - Dependencies: NSView, refresh.
        override func layout() {
            super.layout()
            refresh()
        }

        /// - Input: current local marker hierarchy.
        /// - Output: no value; observes one exact native clip/window/document.
        /// - What: subscribes synchronously as the document mounts or rebinds.
        /// - Dependencies: NSScrollView, NotificationCenter.
        private func refresh() {
            guard let ledger, let oldLease = lease, oldLease.scope != nil,
                  ledger.activeLease == oldLease,
                  let window, let native = enclosingScrollView,
                  native.window === window, let doc = native.documentView, isDescendant(of: doc) else {
                if window != nil && !teardownCaptured { capture() }
                return
            }
            let localClip = native.contentView
            let windowIdentity = ObjectIdentifier(window)
            // A temporarily stale scene descriptor cannot authorize geometry
            // from a different physical window. A scope rebind resets this fence.
            if let boundWindowIdentity, boundWindowIdentity != windowIdentity {
                stopNotifications()
                ledger.record(lease: oldLease, geometry: nil)
                return
            }
            if scroll !== native || clip !== localClip || document !== doc || attachedWindow !== window
                || boundsToken == nil || frameToken == nil || clipFrameToken == nil {
                stopNotifications()
                if boundWindowIdentity != nil {
                    guard let renewed = ledger.rebind(lease: oldLease, scope: scope) else { return }
                    lease = renewed
                }
                boundWindowIdentity = windowIdentity
                teardownCaptured = false
                scroll = native
                clip = localClip
                document = doc
                attachedWindow = window
                localClip.postsBoundsChangedNotifications = true
                localClip.postsFrameChangedNotifications = true
                doc.postsFrameChangedNotifications = true
                let center = NotificationCenter.default
                let observedLease = lease
                let observedAttachment = UUID()
                attachmentToken = observedAttachment
                let callback: @Sendable (Notification) -> Void = { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.lease == observedLease,
                              self.attachmentToken == observedAttachment else { return }
                        self.capture()
                        self.viewportWake.observe(token: observedAttachment)
                    }
                }
                boundsToken = center.addObserver(forName: NSView.boundsDidChangeNotification,
                                                  object: localClip, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.lease == observedLease,
                              self.attachmentToken == observedAttachment else { return }
                        self.capture()
                        self.revealController?.noteNativeBoundsChanged(token: observedAttachment)
                        self.viewportWake.observe(token: observedAttachment)
                    }
                }
                frameToken = center.addObserver(forName: NSView.frameDidChangeNotification,
                                                 object: doc, queue: nil, using: callback)
                clipFrameToken = center.addObserver(forName: NSView.frameDidChangeNotification,
                                                     object: localClip, queue: nil, using: callback)
            }
            if let lease { ledger.recordLazyNativeMapping(lease: lease, marker: self, scroll: native, clip: localClip, document: doc, window: window) }
            capture()
            if let revealController, let revealOwner, let lease, let attachmentToken {
                revealController.attach(marker: self, scroll: native, clip: localClip,
                                        document: doc, window: window, ledger: ledger,
                                        lease: lease, owner: revealOwner, token: attachmentToken, proposal: proposalSize)
                viewportWake.configure(controller: revealController, window: window, scroll: native,
                                       token: attachmentToken, callback: onViewportTransition)
                revealController.bindViewportWake(viewportWake, token: attachmentToken)
            }
        }

        /// - Input: marker still about to leave its local native attachment.
        /// - Output: no value; retains the final valid geometry, or nil.
        /// - What: captures before ancestry disappears, then stops observation.
        ///   A second normal teardown callback must not overwrite that receipt.
        /// - Dependencies: capture, stopNotifications.
        private func captureBeforeDetach() {
            guard !teardownCaptured else { return }
            teardownCaptured = true
            if attachmentToken != nil {
                capture()
            } else if let lease {
                ledger?.record(lease: lease, geometry: nil)
            }
            stopNotifications()
        }

        /// - Input: this marker's current local native attachment.
        /// - Output: no value; records a verified scalar geometry or nil.
        /// - What: O(1) document/clip/window checks and physical-pixel math.
        /// - Dependencies: ChatScrollMath, ChatScrollLogic.
        private func capture() {
            guard let ledger, let lease else { return }
            guard let scroll, let clip, let document, let attachedWindow,
                  window === attachedWindow, enclosingScrollView === scroll,
                  scroll.window === attachedWindow, scroll.contentView === clip,
                  scroll.documentView === document, isDescendant(of: document),
                  let geometry = Self.localGeometry(document: document, clip: clip, scale: attachedWindow.backingScaleFactor)
            else {
                ledger.record(lease: lease, geometry: nil)
                return
            }
            ledger.record(lease: lease, geometry: geometry)
        }

        /// - Input: exact native document/clip and backing scale.
        /// - Output: normalized offset toward the bottom or nil on invalid layout.
        /// - What: never scans row views or queries a global bridge.
        /// - Dependencies: native coordinate conversion, ChatScrollMath.
        private static func localGeometry(document: NSView, clip: NSClipView,
                                          scale: CGFloat) -> PassiveChatRemountLedger.Geometry? {
            let bounds = document.bounds
            let visible = document.convert(clip.bounds, from: clip)
            guard bounds.width > 0, bounds.height > 0, visible.width > 0, visible.height > 0,
                  bounds.minX.isFinite, bounds.maxX.isFinite,
                  bounds.minY.isFinite, bounds.maxY.isFinite,
                  visible.minX.isFinite, visible.maxX.isFinite,
                  visible.minY.isFinite, visible.maxY.isFinite,
                  abs(visible.height - clip.bounds.height) < 0.001,
                  abs(document.frame.height - bounds.height) < 0.001,
                  scale.isFinite, scale > 0 else { return nil }
            let offset = document.isFlipped ? visible.minY - bounds.minY : bounds.maxY - visible.maxY
            let maximum = ChatScrollMath.maxOffset(contentHeight: bounds.height, viewportHeight: visible.height)
            guard offset.isFinite, maximum.isFinite else { return nil }
            return .init(offsetY: offset, maxOffsetY: maximum, backingScale: scale,
                         isAtPhysicalBottom: ChatScrollLogic.isAtPhysicalBottom(
                            offsetY: offset, maxOffsetY: maximum, backingScale: scale))
        }

        /// - Input: this marker’s current local observer tokens and attachment token.
        /// - Output: no value; releases only its registered observers and weak references.
        /// - What: invalidates the reveal controller token without disabling other observers.
        /// - Dependencies: NotificationCenter, PassiveEagerRevealAnchorController.detach.
        private func stopNotifications() {
            if let lease { ledger?.clearLazyNativeMapping(lease: lease, marker: self) }
            viewportWake.detach()
            if let attachmentToken { revealController?.detach(token: attachmentToken) }
            if let boundsToken { NotificationCenter.default.removeObserver(boundsToken) }
            if let frameToken { NotificationCenter.default.removeObserver(frameToken) }
            if let clipFrameToken { NotificationCenter.default.removeObserver(clipFrameToken) }
            boundsToken = nil
            frameToken = nil
            clipFrameToken = nil
            attachmentToken = nil
            scroll = nil
            clip = nil
            document = nil
            attachedWindow = nil
        }

        /// - Input: this marker’s current ledger, scope, lease and observer state.
        /// - Output: no value; clears only this marker’s owned state.
        /// - What: captures before detachment, ends the exact lease and drops local references.
        /// - Dependencies: captureBeforeDetach, PassiveChatRemountLedger.end.
        func detach() {
            captureBeforeDetach()
            if let lease { ledger?.end(lease: lease) }
            lease = nil
            ledger = nil
            scope = nil
            revealController = nil
            revealOwner = nil
            onViewportTransition = nil
            proposalSize = nil
            boundWindowIdentity = nil
            teardownCaptured = false
        }
    }
}
