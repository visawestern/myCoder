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
    @Test func mountedScenesResolveOnlyTheirOwnWindowsAcrossCloseAndReopen() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let registry = AppWindowRegistry()
        let a = AppState(defaults: TestDefaults("command-a"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        let b = AppState(defaults: TestDefaults("command-b"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        let first = mount(registry: registry, state: a, x: -18000)
        let second = mount(registry: registry, state: b, x: -19000)
        let foreign = NSWindow(
            contentRect: NSRect(x: -20000, y: -19000, width: 100, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: false)
        foreign.isReleasedWhenClosed = false
        defer {
            if first.isVisible { first.close() }
            second.close()
            foreign.close()
        }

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
        first.makeKeyAndOrderFront(nil)
        try await waitForOwner(a, in: first, registry: registry, stage: "same window reopened")
        #expect(first.contentView === retainedHost)
        #expect(registry.state(for: second) === b)
        #expect(menu.perform(.showSearch, forKeyWindow: first))
        #expect(a.showSearch)
    }

    /// - Input: expected owner, native window, registry and named lifecycle stage.
    /// - Output: association observed or a bounded test failure.
    /// - What: lets AppKit deliver pending attach/focus events without remounting the host.
    /// - Dependencies: ContinuousClock, Task.sleep, AppWindowRegistry.state.
    private func waitForOwner(_ state: AppState, in window: NSWindow,
                              registry: AppWindowRegistry, stage: String) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while registry.state(for: window) !== state && ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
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
    private func mount(registry: AppWindowRegistry, state: AppState, x: CGFloat) -> NSWindow {
        let bounds = NSRect(x: x, y: -19000, width: 100, height: 100)
        let host = NSHostingView(rootView: Color.clear.background {
            AppWindowRegistration(registry: registry, state: state)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        })
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(bounds.origin)
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        return window
    }
}
