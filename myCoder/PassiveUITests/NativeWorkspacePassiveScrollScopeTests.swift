import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor
private final class PassiveScrollScopeReceipt {
    var sceneID: UUID?
    var poolOwnerID: UUID?
    var renderedOwnerID: UUID?
    var handle: PassiveChatScrollHandle?
}

private struct PassiveScrollScopeFixtureSurface: View {
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @Environment(\.passiveTextPoolReturnAuthorization) private var poolAuthorization
    @Environment(\.workspacePassiveScrollHandle) private var injected
    @Environment(WorkspaceRenderedRowsPresentation.self) private var renderedOwner
    @State private var resolver = WorkspacePassiveScrollScope()
    let receipt: PassiveScrollScopeReceipt

    var body: some View {
        Text("Passive scroll scope fixture")
            .onAppear {
                receipt.sceneID = sceneID
                receipt.poolOwnerID = poolAuthorization?.ownerID
                receipt.renderedOwnerID = renderedOwner.ownerID
                receipt.handle = resolver.resolve(sceneID: sceneID, injected: injected)
            }
    }
}

private final class PassiveScrollScopeFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The actual ordinary scene environment owns the future passive handle;
/// no scroll consumer is activated by this fixture or by this injection.
@MainActor
@Suite("Mounted passive scroll handle ownership", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspacePassiveScrollScopeTests {
    @Test("Two actual scene scopes retain distinct exact handles and a closing peer cannot change the survivor")
    func mountedSceneHandles() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let pool = RenderedTextViewPool()
        let first = PassiveScrollScopeReceipt(), second = PassiveScrollScopeReceipt()
        let a = mount(PassiveScrollScopeFixtureSurface(receipt: first)
            .modifier(WorkspaceSidebarSceneScope(pool: pool)), offset: 0)
        let b = mount(PassiveScrollScopeFixtureSurface(receipt: second)
            .modifier(WorkspaceSidebarSceneScope(pool: pool)), offset: 440)
        defer { close(a); close(b) }

        try await wait([a, b]) { first.handle != nil && second.handle != nil }
        let handleA = try #require(first.handle)
        let handleB = try #require(second.handle)
        let ownerA = try #require(first.sceneID)
        let ownerB = try #require(second.sceneID)
        #expect(handleA !== handleB && ownerA != ownerB)
        #expect(handleA.sceneID == ownerA && ownerA == first.poolOwnerID && ownerA == first.renderedOwnerID)
        #expect(handleB.sceneID == ownerB && ownerB == second.poolOwnerID && ownerB == second.renderedOwnerID)
        #expect(!handleA.isDirectFixture && !handleB.isDirectFixture)
        #expect(!handleA.hasCurrentNativeMapping && !handleB.hasCurrentNativeMapping)

        let resolver = WorkspacePassiveScrollScope()
        #expect(resolver.resolve(sceneID: ownerA, injected: handleA) === handleA)
        let denied = resolver.resolve(sceneID: ownerA, injected: handleB)
        #expect(denied !== handleA && denied !== handleB)
        #expect(denied.sceneID == nil && !denied.isDirectFixture && !denied.hasCurrentNativeMapping)
        #expect(resolver.resolve(sceneID: ownerA, injected: nil) === denied)
        #expect(resolver.resolve(sceneID: nil, injected: handleB) === denied)
        let direct = resolver.resolve(sceneID: nil, injected: nil)
        #expect(direct !== denied && direct.isDirectFixture && direct.sceneID == nil)
        #expect(resolver.resolve(sceneID: nil, injected: nil) === direct)
        #expect(resolver.resolve(sceneID: ownerA, injected: direct) === denied)
        #expect(resolver.resolve(sceneID: nil, injected: direct) === denied)

        close(a)
        b.contentView?.layoutSubtreeIfNeeded()
        #expect(second.handle === handleB && second.sceneID == ownerB)
        #expect(resolver.resolve(sceneID: ownerB, injected: handleB) === handleB)
        #expect(!handleB.hasCurrentNativeMapping)
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = PassiveScrollScopeFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                                      backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func wait(_ windows: [NSWindow], until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
