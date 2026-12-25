import AppKit
import MyCoderServices

/// Native implementation of the transparent passive scroll document marker.
@MainActor
final class PassiveChatRemountNativeMarker: NSView {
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
    private var lazyWindowTokens: [NSObjectProtocol] = []
    private var lazyWindowAttachment: UUID?
    private var lazyViewportWakeID: UUID?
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
            observeNativeGeometry(clip: localClip, document: doc)
        }
        if let lease {
            ledger.recordLazyNativeMapping(lease: lease, marker: self, scroll: native, clip: localClip, document: doc, window: window)
            if let attachmentToken { configureLazyWindowObservers(window: window, lease: lease, token: attachmentToken) }
        }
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

    /// - Input: current exact native clip/document already bound to this marker.
    /// - Output: one attachment token and its owned bounds/frame callbacks.
    /// - What: captures the same local geometry and eager wake in notification order.
    /// - Dependencies: NotificationCenter, current lease and capture.
    private func observeNativeGeometry(clip localClip: NSClipView, document doc: NSView) {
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

    /// - Input: one actual window, exact lease and native attachment token.
    /// - Output: lazy-only visibility and closing observers tied to this marker.
    /// - What: existing eager wake keeps its own observers; no global window
    ///   state, duplicate eager observations or row scan on window changes.
    /// - Dependencies: capture and exact lazy viewport accounting.
    private func configureLazyWindowObservers(window: NSWindow, lease: PassiveChatRemountLedger.Lease,
                                              token: UUID) {
        guard revealController == nil else {
            clearLazyWindowObservers()
            return
        }
        guard lazyWindowAttachment != token else { return }
        clearLazyWindowObservers()
        lazyWindowAttachment = token
        let center = NotificationCenter.default
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            let observer = center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.lease == lease, self.attachmentToken == token,
                          self.lazyWindowAttachment == token else { return }
                    self.capture()
                }
            }
            lazyWindowTokens.append(observer)
        }
        let closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.lease == lease, self.attachmentToken == token,
                      self.lazyWindowAttachment == token else { return }
                if let ledger = self.ledger {
                    let prior = ledger.lazyViewportEpoch
                    ledger.closeLazyViewport(lease: lease)
                    if ledger.lazyViewportEpoch != prior {
                        self.requestLazyViewportWake(lease: lease, token: token)
                    }
                }
            }
        }
        lazyWindowTokens.append(closing)
    }

    /// - Input: this marker's owned lazy visibility observer tokens.
    /// - Output: no old window callbacks survive rebind or eager ownership.
    /// - What: remove only these local notification registrations.
    /// - Dependencies: NotificationCenter.
    private func clearLazyWindowObservers() {
        lazyViewportWakeID = nil
        for observer in lazyWindowTokens { NotificationCenter.default.removeObserver(observer) }
        lazyWindowTokens.removeAll()
        lazyWindowAttachment = nil
    }

    /// - Input: exact lazy geometry attachment whose scalar epoch changed.
    /// - Output: at most one deferred local reader signal, never visibility authority.
    /// - What: coalesce movement (including away and return) into the newest
    ///   observation, fence every stale/rebound callback, and also notify loss
    ///   of visibility. The receiving scene must independently prove visibility.
    /// - Dependencies: attachment token, active lease, unique wake ID and main queue.
    private func requestLazyViewportWake(lease: PassiveChatRemountLedger.Lease, token: UUID) {
        guard revealController == nil, onViewportTransition != nil,
              self.lease == lease, attachmentToken == token, lazyWindowAttachment == token,
              ledger?.activeLease == lease, lazyViewportWakeID == nil else { return }
        let wakeID = UUID()
        lazyViewportWakeID = wakeID
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lazyViewportWakeID == wakeID else { return }
            self.lazyViewportWakeID = nil
            guard self.revealController == nil, self.lease == lease, self.attachmentToken == token,
                  self.lazyWindowAttachment == token, self.ledger?.activeLease == lease else { return }
            self.onViewportTransition?()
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
        let priorEpoch = ledger.lazyViewportEpoch
        defer {
            if let attachmentToken, ledger.lazyViewportEpoch != priorEpoch {
                requestLazyViewportWake(lease: lease, token: attachmentToken)
            }
        }
        guard let scroll, let clip, let document, let attachedWindow,
              window === attachedWindow, enclosingScrollView === scroll,
              scroll.window === attachedWindow, scroll.contentView === clip,
              scroll.documentView === document, isDescendant(of: document),
              let geometry = Self.localGeometry(document: document, clip: clip, scale: attachedWindow.backingScaleFactor)
        else {
            ledger.record(lease: lease, geometry: nil)
            ledger.recordLazyViewport(lease: lease, enabled: false)
            return
        }
        ledger.record(lease: lease, geometry: geometry)
        ledger.recordLazyViewport(lease: lease, enabled: revealController == nil && attachmentToken != nil
            && lazyWindowAttachment == attachmentToken)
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
        if let lease {
            ledger?.recordLazyViewport(lease: lease, enabled: false)
            ledger?.clearLazyNativeMapping(lease: lease, marker: self)
        }
        clearLazyWindowObservers()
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
