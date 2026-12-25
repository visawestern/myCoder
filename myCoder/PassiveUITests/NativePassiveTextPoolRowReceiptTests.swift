import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class PassiveRowReceiptFixtureState {
    var displayedChat = "synthetic-a"
    var rowChat = "synthetic-a"
    var visible = true
}

/// Mirrors the production row's constant visual input and EquatableView
/// boundary. Provenance comes from the environment outside this boundary.
@MainActor
private struct PassiveRowReceiptEquatableLeaf: View, Equatable {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    let root: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.root == rhs.root
    }

    var body: some View {
        SelectableMarkdownTextView(
            text: "Synthetic passive row.",
            fontSize: 14,
            textColor: Self.appearance.color(\.textPrimary),
            projectRoot: root,
            isLightInterface: true,
            appearance: Self.appearance
        )
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Native passive scopes and real text view lifecycle on fictional values.
/// No AppState, database, user profile, model or active input.
@MainActor
@Suite("Passive detached text-row provenance", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveTextPoolRowReceiptTests {
    @MainActor
    private struct Probe: View {
        let state: PassiveRowReceiptFixtureState
        let root: String

        var body: some View {
            Group {
                if state.visible {
                    PassiveRowReceiptEquatableLeaf(root: root)
                        .equatable()
                        .modifier(PassiveTextPoolRowScope(chatID: state.rowChat, messageID: "synthetic-row"))
                } else {
                    Color.clear
                }
            }
            .frame(width: 360, height: 180)
            .modifier(PassiveChatDisplayScope(chatID: state.displayedChat, projectRoot: root))
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        let host: NSView

        init<V: View>(_ root: V, index: Int) {
            let frame = NSRect(x: -19000 - CGFloat(index) * 500, y: -19000, width: 360, height: 180)
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            guard window.contentView != nil else { return }
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    @Test("Same chat in two windows, A-B-A rebind and actual detach preserve only exact provenance")
    func exactMountedAndDetachedReceipt() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-row-receipt-\(UUID().uuidString)").path
        try #require(!FileManager.default.fileExists(atPath: root))
        let aState = PassiveRowReceiptFixtureState(), bState = PassiveRowReceiptFixtureState()
        let a = Mount(Probe(state: aState, root: root).modifier(WorkspaceSidebarSceneScope()), index: 0)
        let b = Mount(Probe(state: bState, root: root).modifier(WorkspaceSidebarSceneScope()), index: 1)
        defer { a.close(); b.close() }

        try await wait([a, b]) {
            textView(in: a.host)?.renderPoolRowReceipt != nil
                && textView(in: b.host)?.renderPoolRowReceipt != nil
        }
        let aNative = try #require(textView(in: a.host))
        let bNative = try #require(textView(in: b.host))
        let first = try #require(aNative.renderPoolRowReceipt)
        let other = try #require(bNative.renderPoolRowReceipt)
        #expect(first.display.windowID != other.display.windowID)
        #expect(first.display.chatID == "synthetic-a" && other.display.chatID == "synthetic-a")
        #expect(first.messageID == "synthetic-row" && other.messageID == first.messageID)

        // Rebind display before the old row catches up: no stale owner accepted.
        aState.displayedChat = "synthetic-b"
        try await wait([a, b]) {
            textView(in: a.host) === aNative && aNative.renderPoolRowReceipt == nil
        }
        #expect(bNative.renderPoolRowReceipt == other)
        aState.rowChat = "synthetic-b"
        try await wait([a, b]) {
            textView(in: a.host) === aNative
                && aNative.renderPoolRowReceipt?.display.chatID == "synthetic-b"
        }
        let middle = try #require(aNative.renderPoolRowReceipt)
        #expect(middle.display.displayGeneration != first.display.displayGeneration)

        aState.rowChat = "synthetic-a"
        aState.displayedChat = "synthetic-a"
        try await wait([a, b]) {
            textView(in: a.host) === aNative
                && aNative.renderPoolRowReceipt?.display.chatID == "synthetic-a"
                && aNative.renderPoolRowReceipt != first
        }
        let final = try #require(aNative.renderPoolRowReceipt)
        #expect(final.display.windowID == first.display.windowID)
        #expect(final.display.displayGeneration != first.display.displayGeneration)
        #expect(final.display.displayGeneration != middle.display.displayGeneration)
        #expect(bNative.renderPoolRowReceipt == other)

        // Only inject a passive pool; SwiftUI performs real dismantle.
        let pool = RenderedTextViewPool()
        let renderKey = try #require(aNative.renderPoolKey)
        aNative.renderPool = pool
        aState.visible = false
        try await wait([a, b]) {
            pool.occupancy(receipt: final) == 1 && aNative.superview == nil && aNative.window == nil
        }
        #expect(pool.occupancy(receipt: first) == 0)
        #expect(pool.occupancy(receipt: middle) == 0)
        #expect(pool.occupancy(receipt: other) == 0)
        // The entry's value is immutable; changing the detached view property
        // cannot rewrite the receipt that was observed at its real detach.
        aNative.renderPoolRowReceipt = nil
        #expect(pool.occupancy(receipt: final) == 1)
        #expect(pool.dequeue(key: renderKey, owner: final.display.windowID) === aNative)
        #expect(pool.occupancy(receipt: final) == 0)
        #expect(bNative.renderPoolRowReceipt == other)
        #expect(!FileManager.default.fileExists(atPath: root))
    }

    @Test("Lazy row receipts reject a changed chat or project root without relabeling the feed")
    func immutableCaptureRejectsChangedInputs() {
        let capture = PassiveChatDisplayCapture(chatID: "synthetic-a", projectRoot: "/fixture/a")
        #expect(capture.confirmedChatID(chatID: "synthetic-a", projectRoot: "/fixture/a") == "synthetic-a")
        #expect(capture.confirmedChatID(chatID: "synthetic-b", projectRoot: "/fixture/a") == nil)
        #expect(capture.confirmedChatID(chatID: "synthetic-a", projectRoot: "/fixture/b") == nil)
        #expect(capture.confirmedChatID(chatID: nil, projectRoot: "/fixture/a") == nil)
    }

    @Test("Anonymous and mismatched owner returns cannot acquire a row receipt")
    func unknownReceiptStaysUnknown() throws {
        let owner = UUID()
        let other = UUID()
        let receipt = PassiveTextPoolRowReceipt(display: .init(
            windowID: owner, chatID: "synthetic-a", displayGeneration: UUID()), messageID: "row")
        let key = MarkdownAttributedStringBuilder.RenderKey(
            text: "fake", fontSize: 14, textColorRGBA: 0xFFFFFFFF, isLight: false,
            lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
            codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
        let pool = RenderedTextViewPool()
        pool.enqueue(PathClickTextView(), key: key, rowReceipt: receipt)
        pool.enqueue(PathClickTextView(), key: key, owner: other, rowReceipt: receipt)
        #expect(pool.occupancy(receipt: receipt) == 0)
        #expect(pool.occupancy.views == 2)
        pool.enqueue(PathClickTextView(), key: key, owner: owner, rowReceipt: receipt)
        #expect(pool.occupancy(receipt: receipt) == 1)
        #expect(pool.occupancy.views == 3)
    }

    private func textView(in view: NSView) -> PathClickTextView? {
        if let text = view as? PathClickTextView { return text }
        for subview in view.subviews {
            if let text = textView(in: subview) { return text }
        }
        return nil
    }

    private func wait(_ mounts: [Mount], until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed(), ContinuousClock.now < deadline {
            for mount in mounts {
                mount.host.layoutSubtreeIfNeeded()
                mount.window.displayIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(observed(), "The native passive row provenance did not arrive")
    }
}
