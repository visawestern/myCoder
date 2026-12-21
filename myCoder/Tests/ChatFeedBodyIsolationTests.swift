import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Measures the real feed body in one mounted window, not just Combine notifications.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ChatFeedBodyIsolationTests {
    private final class BodyPasses {
        var count = 0
        var lastMessageID: String?
        var panelSize: CGSize?
        var renderedConnection: Bool?
    }

    @Test("A provider health update changes its reader without rebuilding the mounted chat feed")
    func providerConnectivityDoesNotRebuildFeed() async throws {
        try #require(TestRunDetector.isRunningTests)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-feed-body-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record("Could not remove the synthetic chat feed directory: \(error)")
            }
        }
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: root)
        try #require(bridge.db.isInMemory)
        let state = AppState(defaults: TestDefaults("mounted-feed-body"), databaseBridge: bridge)
        try #require(state.registryHomeDirectory.deletingLastPathComponent().resolvingSymlinksInPath().path
            == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path)
        let chat = state.createStandaloneSession(title: "Body count fixture")
        state.selectedSession = chat
        state.selectedProviderID = "fixture-provider"
        state.providerConnectivity = ["fixture-provider": false]
        let store = MessageStore(bridge: bridge)
        try #require(!state.serverConnected)

        let passes = BodyPasses()
        let view = VStack(spacing: 0) {
            ChatPanelView(messageStore: store) { lastMessageID in
                passes.count += 1
                passes.lastMessageID = lastMessageID
            }
            .onGeometryChange(for: CGSize.self) { geometry in
                geometry.size
            } action: { size in
                passes.panelSize = size
            }
            StatusBarView { connected in
                passes.renderedConnection = connected
            }
        }
        .environmentObject(state)
        .environment(state.environment)
        .environment(state.uiServices)
        _ = NSApplication.shared
        let frame = NSRect(x: -19000, y: -19000, width: 900, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        try await waitForLayout(window) {
            store.loadedSessionID == chat.id && passes.count > 0 && passes.renderedConnection == false
        }
        let first = Message(role: .user, content: "Before provider change")
        store.append(first, to: chat.id)
        try await waitForLayout(window) { passes.lastMessageID == first.id }
        let settled = try await quiescentBodyCount(window, passes: passes)

        let settledSize = try #require(passes.panelSize)
        try #require(settledSize.width > 0 && settledSize.height > 0)
        for connected in [true, false] {
            state.providerConnectivity["fixture-provider"] = connected
            // Positive control: the native status bar, not a separate observer,
            // must see the change before we check that the feed stayed quiet.
            try await waitForLayout(window) { passes.renderedConnection == connected }
            for _ in 0..<8 {
                try await layoutTick(window)
            }
            #expect(passes.panelSize == settledSize, "The status bar must not resize the chat")
            #expect(passes.count == settled, "A provider-only update must not evaluate the chat feed again")
        }

        let second = Message(role: .assistant, content: "After provider change")
        store.append(second, to: chat.id)
        try await waitForLayout(window) { passes.lastMessageID == second.id }
        #expect(passes.count > settled)
    }

    /// - Input: mounted window and condition to await.
    /// - Output: condition met, or a bounded test failure.
    /// - What: pumps the same host rather than replacing its view.
    /// - Dependencies: ContinuousClock, layoutTick.
    private func waitForLayout(_ window: NSWindow, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() && ContinuousClock.now < deadline {
            try await layoutTick(window)
        }
        try #require(condition())
    }

    /// - Input: mounted window and body counter.
    /// - Output: count after several consecutive unchanged layout ticks.
    /// - What: separates startup and message layout from the provider-only measurement.
    /// - Dependencies: ContinuousClock, layoutTick.
    private func quiescentBodyCount(_ window: NSWindow, passes: BodyPasses) async throws -> Int {
        var stableTicks = 0
        var recent = passes.count
        let deadline = ContinuousClock.now + .seconds(4)
        while stableTicks < 8 && ContinuousClock.now < deadline {
            try await layoutTick(window)
            stableTicks = passes.count == recent ? stableTicks + 1 : 0
            recent = passes.count
        }
        try #require(stableTicks == 8)
        return recent
    }

    /// - Input: mounted native window.
    /// - Output: one completed display transaction and opportunity for pending UI work.
    /// - What: drives real SwiftUI rendering on AppKit's event loop.
    /// - Dependencies: NSWindow, Task.sleep.
    private func layoutTick(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(15))
    }
}
