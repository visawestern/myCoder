import AppKit
import SwiftUI

/// The exact active notification sheet visit in one presentation host.
/// Replacing the visit retires only its previous app-local event monitor.
@MainActor
package final class NotificationOutsideClickOwner {
    private var active: UUID?
    private weak var activeWindow: NSWindow?
    private var retirePrevious: (@MainActor () -> Void)?

    package init() {}

    /// - Input: new exact visit, native window and its retirement closure.
    /// - Output: only that visit owns the active outside-click lease.
    /// - What: replaces the prior lease and retires its monitor without touching the new owner.
    /// - Dependencies: active visit and retirement closure.
    fileprivate func claim(_ id: UUID, window: NSWindow, retire: @escaping @MainActor () -> Void) {
        let previous = retirePrevious
        active = id
        activeWindow = window
        retirePrevious = retire
        previous?()
    }

    /// - Input: the retiring attachment visit.
    /// - Output: owner state cleared only for the exact active visit.
    /// - What: prevents a stale monitor from releasing its successor.
    /// - Dependencies: active visit equality.
    fileprivate func release(_ id: UUID) {
        guard active == id else { return }
        active = nil
        activeWindow = nil
        retirePrevious = nil
    }

    /// - Input: captured visit and actual native window.
    /// - Output: true only for the current exact mounted owner.
    /// - What: rejects stale or foreign popover event handlers.
    /// - Dependencies: active visit and native window identity.
    fileprivate func admits(_ id: UUID, in window: NSWindow) -> Bool {
        active == id && activeWindow === window
    }

    /// - Input: exact mounted native window.
    /// - Output: whether the current presentation owns this window.
    /// - What: passive lifetime observation, not an event or dismiss action.
    /// - Dependencies: active owner and window identity.
    func isMounted(in window: NSWindow) -> Bool {
        active != nil && activeWindow === window
    }
}

/// SwiftUI's normal popover keeps its default dismissal behavior. This
/// supplemental monitor covers mouse-down events delivered to another window
/// of this app, and never observes system-wide input or consumes the click.
@MainActor
struct NotificationOutsideClickAttachment: NSViewRepresentable {
    let owner: NotificationOutsideClickOwner
    @Binding var isPresented: Bool

    /// - Input: host owner, binding and native view context.
    /// - Output: the inert attachment prior to native mount.
    /// - What: binds the attachment to the presented sheet without observing global input.
    /// - Dependencies: NotificationOutsideClickView.
    func makeNSView(context: Context) -> NotificationOutsideClickView {
        let view = NotificationOutsideClickView()
        view.update(owner: owner, isPresented: $isPresented)
        return view
    }

    /// - Input: existing native attachment and current binding.
    /// - Output: updated owner state, or its retired monitor.
    /// - What: refreshes the presentation without granting a stale visit another lease.
    /// - Dependencies: NotificationOutsideClickView.update.
    func updateNSView(_ view: NotificationOutsideClickView, context: Context) {
        view.update(owner: owner, isPresented: $isPresented)
    }

    /// - Input: the exact removed native attachment.
    /// - Output: its monitor is retired.
    /// - What: releases only the attachment being dismantled.
    /// - Dependencies: NotificationOutsideClickView.retire.
    static func dismantleNSView(_ view: NotificationOutsideClickView, coordinator: ()) {
        view.retire()
    }
}

@MainActor
final class NotificationOutsideClickView: NSView {
    private var owner: NotificationOutsideClickOwner?
    private var presentation: Binding<Bool>?
    private var visit: UUID?
    private weak var visitWindow: NSWindow?
    private var monitor: Any?
    private var retired = false

    /// - Input: current host owner and its presentation binding.
    /// - Output: mounted observation only for an active, nonretired visit.
    /// - What: retires an old owner before binding an explicitly new host.
    /// - Dependencies: owner identity, binding and installIfMounted.
    func update(owner: NotificationOutsideClickOwner, isPresented: Binding<Bool>) {
        if let previous = self.owner, previous !== owner {
            retire()
            retired = false // an explicitly new host, not a retired visit
        }
        self.owner = owner
        presentation = isPresented
        if !isPresented.wrappedValue, visit != nil { retire() }
        else { installIfMounted() }
    }

    /// - Input: AppKit native attachment transition.
    /// - Output: monitor installed or retired for that exact window.
    /// - What: ends the previous visit when the native window changes.
    /// - Dependencies: viewDidMoveToWindow and installIfMounted.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if visit != nil, window !== visitWindow { retire() }
        else { installIfMounted() }
    }

    /// - Input: exact current native attachment and bound presentation.
    /// - Output: one app-local mouse monitor while mounted.
    /// - What: closes only on an actual event targeting another app window;
    ///   inside clicks, unknown target, retired owners and OS dismissal are untouched.
    /// - Dependencies: AppKit local monitor, immutable visit and exact window identity.
    private func installIfMounted() {
        guard !retired, visit == nil, let owner, let window,
              presentation?.wrappedValue == true else { return }
        let id = UUID()
        visit = id
        visitWindow = window
        owner.claim(id, window: window, retire: { [weak self] in self?.retire() })
        let installed = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self, weak window, weak owner] event in
            guard let self, let window, let owner, self.visit == id, self.window === window,
                  owner.admits(id, in: window), let presentation = self.presentation,
                  presentation.wrappedValue, let destination = event.window, destination !== window else { return event }
            self.retire()
            presentation.wrappedValue = false
            return event
        }
        guard let installed else {
            retire()
            return
        }
        monitor = installed
    }

    /// - Input: none; the observer's own current visit.
    /// - Output: observer is retired, monitor removed, owner released if still current.
    /// - What: a retiring attachment can never regain dismissal permission.
    /// - Dependencies: exact visit, owner and AppKit monitor token.
    func retire() {
        retired = true
        let oldVisit = visit
        visit = nil
        visitWindow = nil
        presentation = nil
        if let monitor {
            self.monitor = nil
            NSEvent.removeMonitor(monitor)
        }
        if let oldVisit { owner?.release(oldVisit) }
    }
}
