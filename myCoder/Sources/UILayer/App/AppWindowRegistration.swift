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
    private weak var closedWindow: NSWindow?
    private var canResumeClosedWindow = false
    private var lease: AppWindowRegistry.Lease?

    /// - Input: current app registry and view state.
    /// - Output: none.
    /// - What: unregisters the previous context before installing a different one.
    /// - Dependencies: relinquishLease, synchronizeWindow.
    func bind(registry: AppWindowRegistry, state: AppState) {
        if self.registry !== registry || self.state !== state {
            relinquishLease()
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
            detach()
            if let window {
                attachedWindow = window
                NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)),
                                                       name: NSWindow.willCloseNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                                       name: NSWindow.didBecomeKeyNotification, object: window)
                if window === closedWindow && window.isKeyWindow && mayResume(window) {
                    closedWindow = nil
                    canResumeClosedWindow = false
                }
            }
        }
        guard lease == nil, let window = attachedWindow, window !== closedWindow,
              let registry, let state else { return }
        lease = registry.register(window: window, state: state)
    }

    /// - Input: the attached window's AppKit close notification.
    /// - Output: none.
    /// - What: revokes the lease while continuing to observe a still-attached retained window.
    /// - Dependencies: NSWindow, relinquishLease.
    @objc private func windowClosed(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === attachedWindow else { return }
        closedWindow = closed
        // Two mounts can share the very same AppState. Only the mount that
        // actually held this window's registration can resume it on reopen.
        canResumeClosedWindow = relinquishLease()
    }

    /// - Input: the attached window's AppKit key notification.
    /// - Output: a renewed lease only for a reopened, still-attached window.
    /// - What: recovers a retained native window without allowing an old view to reclaim another window.
    /// - Dependencies: NSWindow, synchronizeWindow.
    @objc private func windowBecameKey(_ notification: Notification) {
        guard let key = notification.object as? NSWindow, key === attachedWindow,
              key === self.window, key === closedWindow, mayResume(key) else { return }
        closedWindow = nil
        canResumeClosedWindow = false
        synchronizeWindow()
    }

    /// - Input: focused native window that was closed with this view attached.
    /// - Output: whether this previous owner can renew its lease.
    /// - What: refuses a superseded view or a window with a fresh replacement owner.
    /// - Dependencies: AppWindowRegistry.state, canResumeClosedWindow.
    private func mayResume(_ window: NSWindow) -> Bool {
        guard canResumeClosedWindow, let registry else { return false }
        return registry.state(for: window) == nil
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: removes this attachment's observers and lease during actual view teardown.
    /// - Dependencies: NotificationCenter, relinquishLease.
    func detach() {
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
    /// - Output: true when this mount held and relinquished the registry's current generation.
    /// - What: unregisters this exact generation while keeping the attachment observers alive.
    /// - Dependencies: AppWindowRegistry.unregister.
    @discardableResult
    private func relinquishLease() -> Bool {
        defer { lease = nil }
        guard let lease, let registry else { return false }
        return registry.unregister(lease)
    }
}
