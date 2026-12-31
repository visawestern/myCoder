import AppKit
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite(.serialized)
struct AppWindowRegistrationTests {
    private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @Test func mountedScenesResolveOnlyTheirOwnWindowsAcrossCloseAndReopen() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let registry = AppWindowRegistry()
        let a = AppState(defaults: TestDefaults("command-a"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        let b = AppState(defaults: TestDefaults("command-b"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        let first = try mount(registry: registry, state: a, x: -18000)
        defer { close(first) }
        let second = try mount(registry: registry, state: b, x: -19000)
        defer { close(second) }
        let foreign = makeWindow(frame: NSRect(x: -20000, y: -19000, width: 100, height: 100))
        defer { close(foreign) }

        try await waitForOwner(a, in: first, registry: registry, stage: "first mount")
        try await waitForOwner(b, in: second, registry: registry, stage: "second mount")
        #expect(registry.state(for: foreign) == nil)
        #expect(registry.state(for: nil) == nil)
        #expect(registry.liveStates().count == 2)

        let menu = AppWindowCommandRouter(registry: registry)
        a.selectedSession = ChatSession(id: "first-chat")
        b.selectedSession = ChatSession(id: "second-chat")
        #expect(!menu.perform(.showSearch, forKeyWindow: foreign))
        #expect(!a.showSearch && !b.showSearch)
        #expect(menu.perform(.showSearch, forKeyWindow: second))
        #expect(!a.showSearch && b.showSearch)
        #expect(menu.perform(.newTask, forKeyWindow: first))
        #expect(a.selectedSession == nil)
        #expect(b.selectedSession?.id == "second-chat")
        #expect(!menu.perform(.undoLastFileChange, forKeyWindow: first))
        #expect(menu.perform(.undoLastFileChange, forKeyWindow: second))
        #expect(a.shellActionNotice == nil)
        #expect(b.shellActionNotice != nil)

        let retainedHost = try #require(first.contentView)
        first.close()
        #expect(registry.state(for: first) == nil)
        #expect(!menu.perform(.newTask, forKeyWindow: first))
        #expect(registry.state(for: second) === b)
        #expect(registry.liveStates().count == 1)

        // Reopen the same NSWindow with the same host, not a fresh registration.
        if first.contentView !== retainedHost { first.contentView = retainedHost }
        try orderBackOffscreen(first)
        try await waitForOwner(a, in: first, registry: registry, stage: "reopened through native visibility without key focus")
        #expect(registry.state(for: second) === b)
        first.close()
        #expect(registry.state(for: first) == nil)
        if first.contentView !== retainedHost { first.contentView = retainedHost }
        retainedHost.layoutSubtreeIfNeeded()
        try #require(retainedHost.window === first)
        try requireOffscreen(first)
        #expect(!first.isVisible)
        // Deliver the real observer's notification with an explicit synthetic
        // event source. The wrong native window cannot recover this close lease.
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: foreign)
        #expect(registry.state(for: first) == nil)
        #expect(registry.state(for: second) === b)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: first)
        try await waitForOwner(a, in: first, registry: registry, stage: "exact retained-window key notification")
        #expect(first.contentView === retainedHost)
        #expect(!first.isKeyWindow && !first.isVisible, "Notification coverage is not a claim of physical focus")
        #expect(registry.state(for: second) === b)
        #expect(menu.perform(.showSearch, forKeyWindow: first))
        #expect(a.showSearch)
    }

    @Test func undoMenuEligibilityUsesTheExactFocusedSelectionWithoutInvokingRollback() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let registry = AppWindowRegistry()
        let a = AppState(defaults: TestDefaults("undo-menu-a"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        let b = AppState(defaults: TestDefaults("undo-menu-b"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        let windows = (0..<3).map { offset in
            let frame = NSRect(x: -18000 - CGFloat(offset) * 100, y: -19000, width: 100, height: 100)
            return makeWindow(frame: frame)
        }
        defer { windows.forEach { close($0) } }
        for window in windows { try requireOffscreen(window) }
        let (first, second, foreign) = (windows[0], windows[1], windows[2])
        let old = registry.register(window: first, state: a)
        _ = registry.register(window: second, state: b)
        let router = AppWindowCommandRouter(registry: registry)

        b.selectedSession = ChatSession(id: "same-chat")
        #expect(!router.canUndo(focusedOwner: a, forKeyWindow: first))
        #expect(router.canUndo(focusedOwner: b, forKeyWindow: second))
        #expect(!router.canUndo(focusedOwner: b, forKeyWindow: first))
        #expect(!router.canUndo(focusedOwner: a, forKeyWindow: second))
        #expect(!router.canUndo(focusedOwner: nil, forKeyWindow: second))
        #expect(!router.canUndo(focusedOwner: b, forKeyWindow: nil))
        #expect(!router.canUndo(focusedOwner: b, forKeyWindow: foreign))

        a.selectedSession = ChatSession(id: "same-chat")
        b.selectedSession = nil
        #expect(!router.canUndo(focusedOwner: b, forKeyWindow: second))
        #expect(router.canUndo(focusedOwner: a, forKeyWindow: first))
        #expect(!router.canUndo(focusedOwner: a, forKeyWindow: second))
        #expect(registry.unregister(old))
        #expect(!router.canUndo(focusedOwner: a, forKeyWindow: first))
        _ = registry.register(window: first, state: b)
        #expect(!router.canUndo(focusedOwner: a, forKeyWindow: first))
    }

    /// - Input: expected owner, native window, registry and named lifecycle stage.
    /// - Output: association observed or a bounded test failure.
    /// - What: lets AppKit deliver pending attach/focus events without remounting the host.
    /// - Dependencies: ContinuousClock, Task.sleep, AppWindowRegistry.state.
    private func waitForOwner(_ state: AppState, in window: NSWindow,
                              registry: AppWindowRegistry, stage: String) async throws {
        try requireOffscreen(window)
        let deadline = ContinuousClock.now + .seconds(4)
        while registry.state(for: window) !== state && ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
        try requireOffscreen(window)
        try #require(registry.state(for: window) === state,
                     """
                     Stage: \(stage); active=\(NSApp.isActive); keyWindowMatches=\(NSApp.keyWindow === window); \
                     isKeyWindow=\(window.isKeyWindow); canBecomeKey=\(window.canBecomeKey); visible=\(window.isVisible)
                     """)
    }

    /// - Input: shared registry, one owner, and offscreen position.
    /// - Output: a window hosting exactly one SwiftUI registration view.
    /// - What: exercises the same hidden background view as the real scene mounting.
    /// - Dependencies: NSWindow, NSHostingView, AppWindowRegistration.
    private func mount(registry: AppWindowRegistry, state: AppState, x: CGFloat) throws -> NSWindow {
        let bounds = NSRect(x: x, y: -19000, width: 100, height: 100)
        let host = NSHostingView(rootView: Color.clear.background {
            AppWindowRegistration(registry: registry, state: state)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        })
        let window = makeWindow(frame: bounds)
        window.contentView = host
        do {
            try orderBackOffscreen(window)
            host.layoutSubtreeIfNeeded()
            return window
        } catch {
            close(window)
            throw error
        }
    }

    private func makeWindow(frame: NSRect) -> NSWindow {
        let window = OffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.alphaValue = 0
        window.setFrameOrigin(frame.origin)
        return window
    }

    private func requireOffscreen(_ window: NSWindow) throws {
        try #require(!window.canBecomeKey && !window.canBecomeMain)
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0)
        try #require(!NSScreen.screens.contains { $0.frame.intersects(window.frame) })
    }

    private func orderBackOffscreen(_ window: NSWindow) throws {
        try requireOffscreen(window)
        window.orderBack(nil)
        try requireOffscreen(window)
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.close()
        window.contentView = nil
    }
}
