import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Diagnostic only: the actual SwiftUI paste-registration modifier with
/// synthetic stores and no keyboard monitor, pasteboard or app entry point.
@MainActor
@Suite("Mounted paste registration lifetime", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_PASTE_REGISTRATION_FIXTURE"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_DEBUG_PASTE"] == "1"))
struct NativeChatPanelPasteRegistrationLifecycleTests {
    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor fileprivate final class Receipts {
        var appeared = Set<UUID>()
        var disappeared = Set<UUID>()
        var callbackCalls = 0
    }

    @MainActor fileprivate final class CallbackToken {
        let receipts: Receipts
        init(_ receipts: Receipts) { self.receipts = receipts }
    }

    @MainActor fileprivate final class Node {
        let id = UUID()
        let store = MessageAttachmentStore()
        let callback: CallbackToken
        init(_ receipts: Receipts) { callback = CallbackToken(receipts) }
    }

    @MainActor @Observable fileprivate final class MountState {
        var first: Node?
        var second: Node?
    }

    @MainActor private final class WeakWitness {
        weak var store: MessageAttachmentStore?
        weak var callback: CallbackToken?

        init(_ node: Node) {
            store = node.store
            callback = node.callback
        }

        var released: Bool { store == nil && callback == nil }
    }

    @MainActor private struct MountedRoot: View {
        let state: MountState
        let receipts: Receipts
        let coordinator: ChatPasteCoordinator

        var body: some View {
            VStack {
                if let first = state.first { slot(first) }
                if let second = state.second { slot(second) }
            }
            .frame(width: 160, height: 80)
        }

        /// The production modifier is mounted unchanged. Its debug line
        /// proves registration; these separate callbacks witness native appearance.
        private func slot(_ node: Node) -> some View {
            let id = node.id
            return Color.clear
                .frame(width: 40, height: 20)
                .modifier(ChatPanelPasteRegistration(coordinator: coordinator, store: node.store) {
                    [callback = node.callback] _ in
                    callback.receipts.callbackCalls += 1
                })
                .onAppear { receipts.appeared.insert(id) }
                .onDisappear { receipts.disappeared.insert(id) }
        }
    }

    @Test("Real modifier appears, replaces while old is mounted, disappears, and releases both Swift owners")
    func mountedRegistrationRelease() async throws {
        try #require(TestRunDetector.isRunningTests)
        let env = ProcessInfo.processInfo.environment
        try #require(env["MIMO_TEST_MODE"] == "1"
                     && env["MYCODER_NATIVE_PASTE_REGISTRATION_FIXTURE"] == "1"
                     && env["MIMO_DEBUG_PASTE"] == "1")
        // The paste debug flag is process-local and only writes to the
        // synthetic store. No process-wide event hook or paste operation.
        _ = NSApplication.shared
        let coordinator = ChatPasteCoordinator()
        for _ in 0..<4 {
            let witnesses = try await mountCycle(coordinator: coordinator)
            let deadline = ContinuousClock.now + .seconds(3)
            while !witnesses.allSatisfy(\.released), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let released = witnesses.allSatisfy(\.released)
            #expect(released, "Retired stores and captured callbacks must deallocate while coordinator is retained")
            withExtendedLifetime(coordinator) {}
        }
    }

    /// Actual state-to-view lifecycle, no gesture, input, system monitor,
    /// pasteboard, user preference or database access.
    private func mountCycle(coordinator: ChatPasteCoordinator) async throws -> [WeakWitness] {
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let previousKey = NSApp.keyWindow
        let previousPolicy = NSApp.activationPolicy()
        let state = MountState()
        let receipts = Receipts()
        let first = installNode(state: state, receipts: receipts, first: true)
        let firstID = try #require(state.first?.id)
        let frame = NSRect(x: (screens.map(\.frame.minX).min() ?? 0) - 2000,
                           y: (screens.map(\.frame.minY).min() ?? 0) - 2000,
                           width: 160, height: 80)
        try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless],
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: MountedRoot(state: state, receipts: receipts,
                                                                coordinator: coordinator))
        window.setFrameOrigin(frame.origin)
        defer {
            state.first = nil
            state.second = nil
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(isSafe(window, previousKey: previousKey, policy: previousPolicy))
        window.orderBack(nil)
        try #require(isSafe(window, previousKey: previousKey, policy: previousPolicy))
        try await wait("first real registration", window: window) {
            receipts.appeared.contains(firstID) && registered(state.first)
        }

        // Appear the replacement before removing the older view. The exact
        // production register call writes its marker to the new isolated store.
        let second = installNode(state: state, receipts: receipts, first: false)
        let secondID = try #require(state.second?.id)
        try await wait("replacement real registration", window: window) {
            receipts.appeared.contains(secondID) && registered(state.second)
        }
        #expect(!receipts.disappeared.contains(firstID))
        try #require(isSafe(window, previousKey: previousKey, policy: previousPolicy))

        // Retire the older mount while the replacement is still mounted.
        state.first = nil
        try await wait("older view disappearance", window: window) {
            receipts.disappeared.contains(firstID)
        }
        #expect(!receipts.disappeared.contains(secondID))
        state.second = nil
        try await wait("replacement disappearance", window: window) {
            receipts.disappeared.contains(secondID)
        }
        #expect(receipts.appeared == [firstID, secondID])
        #expect(receipts.disappeared == [firstID, secondID])
        #expect(receipts.callbackCalls == 0)
        try #require(isSafe(window, previousKey: previousKey, policy: previousPolicy))
        // Close and release the native tree before checking weak witnesses in
        // the caller; SwiftUI may retain transient view values until teardown.
        return [first, second]
    }

    private func installNode(state: MountState, receipts: Receipts, first: Bool) -> WeakWitness {
        let node = Node(receipts)
        if first { state.first = node } else { state.second = node }
        return WeakWitness(node)
    }

    private func registered(_ node: Node?) -> Bool {
        node?.store.lastPasteDebugLine == "Paste monitor ready — press ⌘V or Edit → Paste"
    }

    private func isSafe(_ window: NSWindow, previousKey: NSWindow?,
                        policy: NSApplication.ActivationPolicy) -> Bool {
        !window.canBecomeKey && !window.canBecomeMain && !window.isKeyWindow
            && !window.isMainWindow && window.alphaValue == 0 && window.ignoresMouseEvents
            && NSApp.keyWindow === previousKey && NSApp.activationPolicy() == policy
            && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) }
    }

    private func wait(_ phase: String, window: NSWindow, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if ready() { return }
        } while ContinuousClock.now < deadline
        try #require(ready(), "Mount lifecycle: \(phase)")
    }
}
