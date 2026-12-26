import AppKit
import Combine
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
import MyCoderTestSupport

/// Keep native scroll fixtures out of the user’s focus chain.
@MainActor
private final class ScrollFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MyCoderWorkspaceWindowsScrollTests {
    @Test func scrollCommandsUseOnlyTheSelectedNativeDocument() async throws {
        _ = NSApplication.shared
        let defaults = TestDefaults("workspace-scroll")
        defer { defaults.removeDomain() }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        let left = a.environment.chatScrollBridge
        let right = b.environment.chatScrollBridge
        #expect(left !== right && left !== ChatScrollBridge.shared)
        let fixture = { (bridge: ChatScrollBridge, x: CGFloat) -> NSWindow in
            let frame = NSRect(x: x, y: -18000, width: 480, height: 240)
            let window = ScrollFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            let scroll = NSScrollView(frame: NSRect(origin: .zero, size: frame.size))
            let document = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 2000))
            scroll.documentView = document
            window.contentView = scroll
            window.orderBack(nil)
            bridge.attach(from: document)
            return window
        }
        let first = fixture(left, -18000)
        let second = fixture(right, -19000)
        defer { first.close(); second.close() }
        #expect(left.resolvedScrollView()?.window === first)
        #expect(right.resolvedScrollView()?.window === second)
        let server = MyCoderAPIServer()
        server.appStateProvider = { a }
        _ = left.scrollToTop(source: "test")
        _ = right.scrollToTop(source: "test")
        _ = await server.handleScroll(body: #"{"action":"toBottom"}"#)
        #expect(left.currentSnapshot().offsetY > 0)
        #expect(right.currentSnapshot().offsetY == 0)
        server.appStateProvider = { b }
        _ = await server.handleScroll(body: #"{"action":"toBottom"}"#)
        _ = await server.handleScroll(body: #"{"action":"toTop"}"#)
        #expect(left.currentSnapshot().offsetY > 0)
        #expect(right.currentSnapshot().offsetY == 0)
        server.appStateProvider = { nil }
        let missing = await server.handleScroll(body: #"{"action":"toBottom"}"#)
        #expect(missing.contains("No active window"))
        #expect(await server.handleScroll().contains("No active window"))
        #expect(left.currentSnapshot().offsetY > 0 && right.currentSnapshot().offsetY == 0)
    }

    @Test func expiredBridgeDoesNotBecomeTheProcessScanner() throws {
        let defaults = TestDefaults("workspace-scroll-expiration")
        defer { defaults.removeDomain() }
        var owner: AppState? = MyCoderAppProcess(
            defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory())).makeWorkspaceState()
        let callbacks = ChatScrollPresentationCallbacks(
            sceneID: nil, owner: NSObject(), mountID: UUID(),
            workspaceBridge: owner?.environment.chatScrollBridge,
            anchorJumper: { _, _ in }, onScroll: { _ in }, onGeometryChange: {})
        #expect(callbacks.signalBridge === owner?.environment.chatScrollBridge)
        owner = nil
        #expect(callbacks.signalBridge == nil)
    }
}
