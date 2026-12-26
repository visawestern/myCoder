import AppKit
import SwiftUI

import MyCoderCore

package typealias AppWindowRegistry = WindowContextRegistry<NSWindow, AppState>

/// Background view that leases the scene's state to the exact AppKit window
/// hosting it. Command handlers ask the registry about the current key window.
@MainActor
package struct AppWindowRegistration: NSViewRepresentable {
    private let registry: AppWindowRegistry
    private let state: AppState

    /// - Input: the app's registry and this scene's state owner.
    /// - Output: background view for this scene only.
    /// - What: connects a real window when mounted without observing global focus.
    /// - Dependencies: AppWindowRegistry.
    package init(registry: AppWindowRegistry, state: AppState) {
        self.registry = registry
        self.state = state
    }

    /// - Input: SwiftUI representable context.
    /// - Output: an AppKit window association view.
    /// - What: configures the initial state before attachment.
    /// - Dependencies: RegistrationView.
    package func makeNSView(context: Context) -> NSView {
        let view = RegistrationView()
        view.bind(registry: registry, state: state)
        return view
    }

    /// - Input: mounted view and SwiftUI context.
    /// - Output: none.
    /// - What: refreshes a replacement owner without churning unchanged leases.
    /// - Dependencies: RegistrationView.bind.
    package func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? RegistrationView)?.bind(registry: registry, state: state)
    }

    /// - Input: the old native view and its empty coordinator.
    /// - Output: none.
    /// - What: uninstalls the view's own lease on SwiftUI teardown.
    /// - Dependencies: RegistrationView.detach.
    package static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? RegistrationView)?.detach()
    }
}

@MainActor
private final class RegistrationView: NSView {
    private weak var registry: AppWindowRegistry?
    private weak var state: AppState?
    private weak var attachedWindow: NSWindow?
    private var visibility: NSKeyValueObservation?
    private weak var closedWindow: NSWindow?
    private var closedLease: AppWindowRegistry.Lease?
    private var lease: AppWindowRegistry.Lease?

    /// - Input: current app registry and view state.
    /// - Output: none.
    /// - What: unregisters the previous context before installing a different one.
    /// - Dependencies: relinquishLease, synchronizeWindow.
    func bind(registry: AppWindowRegistry, state: AppState) {
        if self.registry !== registry || self.state !== state {
            relinquishLease()
            releaseClosedLease()
            self.registry = registry
            self.state = state
        }
        synchronizeWindow()
    }

    /// - Input: AppKit has changed the view's hosting window.
    /// - Output: none.
    /// - What: refreshes the lease after the framework attaches or detaches the view.
    /// - Dependencies: NSView, synchronizeWindow.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronizeWindow()
    }

    /// - Input: current native view attachment.
    /// - Output: at most one registration for the attached live window.
    /// - What: follows AppKit attachment; an attached but closed window has no lease until reopened.
    /// - Dependencies: NSWindow notifications, AppWindowRegistry.register.
    private func synchronizeWindow() {
        if attachedWindow !== window {
            detachAttachment()
            if let window {
                if window !== closedWindow {
                    releaseClosedLease()
                    closedWindow = nil
                }
                attachedWindow = window
                NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)),
                                                       name: NSWindow.willCloseNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                                       name: NSWindow.didBecomeKeyNotification, object: window)
                // Reopening while inactive orders the window on screen without a key event.
                visibility = window.observe(\.isVisible, options: [.new]) { [weak self] observed, change in
                    guard change.newValue == true else { return }
                    MainActor.assumeIsolated {
                        guard let self, observed === self.attachedWindow, observed === self.window else { return }
                        self.resumeClosedWindow(observed)
                    }
                }
                if window.isKeyWindow || window.isVisible { resumeClosedWindow(window) }
            }
        }
        guard lease == nil, let window = attachedWindow, window !== closedWindow,
              let registry, let state else { return }
        lease = registry.register(window: window, state: state)
    }

    /// - Input: the attached window's AppKit close notification.
    /// - Output: none.
    /// - What: closes routing immediately but preserves the exact owner's possible reopen.
    /// - Dependencies: NSWindow, AppWindowRegistry.suspendForReopen.
    @objc private func windowClosed(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === attachedWindow else { return }
        closedWindow = closed
        guard let lease else { return }
        self.lease = nil
        if registry?.suspendForReopen(lease) == true {
            closedLease = lease
            if let state, registry?.liveStates().contains(where: { $0 === state }) == false {
                state.workspaceWillClose()
            }
        }
    }

    /// - Input: the attached window's AppKit key notification.
    /// - Output: a renewed lease only for a reopened, still-attached window.
    /// - What: recovers a retained native window without allowing an old view to reclaim another window.
    /// - Dependencies: NSWindow, resumeClosedWindow.
    @objc private func windowBecameKey(_ notification: Notification) {
        guard let key = notification.object as? NSWindow, key === attachedWindow,
              key === self.window else { return }
        resumeClosedWindow(key)
    }

    /// - Input: the newly key native window.
    /// - Output: none; renews only its still-authoritative closed lease.
    /// - What: a newer mount invalidates this receipt even if that mount already left.
    /// - Dependencies: AppWindowRegistry.resumeAfterClose.
    private func resumeClosedWindow(_ window: NSWindow) {
        guard window === closedWindow, let closedLease, let registry, let state else { return }
        self.closedLease = nil
        guard let resumed = registry.resumeAfterClose(closedLease, window: window, state: state) else { return }
        lease = resumed
        closedWindow = nil
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: discards pending reopen authority on teardown, owner or window replacement.
    /// - Dependencies: AppWindowRegistry.unregister.
    private func releaseClosedLease() {
        defer { closedLease = nil }
        if let closedLease { registry?.unregister(closedLease) }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: abandons both the live and any suspended registration on final teardown.
    /// - Dependencies: detachAttachment, releaseClosedLease.
    func detach() {
        detachAttachment()
        releaseClosedLease()
        closedWindow = nil
        registry = nil
        state = nil
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: unhooks the old native window; a close receipt may survive temporary host detachment.
    /// - Dependencies: NotificationCenter, relinquishLease.
    private func detachAttachment() {
        visibility = nil
        if let attachedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification,
                                                       object: attachedWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification,
                                                       object: attachedWindow)
        }
        relinquishLease()
        attachedWindow = nil
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: unregisters this exact live generation while keeping attachment observers alive.
    /// - Dependencies: AppWindowRegistry.unregister.
    private func relinquishLease() {
        defer { lease = nil }
        if let lease { registry?.unregister(lease) }
    }
}
