import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Real native text-view lifecycle, entirely synthetic input and explicit
/// appearance. No AppState, chat, database, settings or input events.
@MainActor
@Suite("Passive text view pool render-key lifecycle", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveTextViewPoolKeyTests {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)

    @MainActor @Observable
    fileprivate final class FixtureState {
        var text = "Synthetic first text."
        var fontSize: CGFloat = 14
        var visible = true
    }

    @MainActor
    private struct Probe: View {
        let state: FixtureState
        let root: String

        var body: some View {
            Group {
                if state.visible {
                    SelectableMarkdownTextView(
                        text: state.text,
                        fontSize: state.fontSize,
                        textColor: NativePassiveTextViewPoolKeyTests.appearance.color(\.textPrimary),
                        projectRoot: root,
                        isLightInterface: true,
                        appearance: NativePassiveTextViewPoolKeyTests.appearance
                    )
                    .frame(width: 320)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Color.clear
                }
            }
            .frame(width: 360, height: 180)
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @Test("Updated native view returns through dismantle under its actual rendered profile")
    func updatedKeyIsUsedOnReturn() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixtureRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-pool-key-\(UUID().uuidString)").path
        try #require(!FileManager.default.fileExists(atPath: fixtureRoot))
        let state = FixtureState()
        let host = NSHostingView(rootView: Probe(state: state, root: fixtureRoot))
        let frame = NSRect(x: -19000, y: -19000, width: 360, height: 180)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        try await wait(host, window) {
            textView(in: host)?.string == state.text
        }
        let native = try #require(textView(in: host))
        let originalKey = try #require(native.renderPoolKey)
        #expect(originalKey.text == state.text)
        #expect(originalKey.fontSize == 14)

        // The same NSView remains mounted while its render profile changes.
        state.text = "Synthetic replacement text."
        state.fontSize = 19
        try await wait(host, window) {
            textView(in: host) === native && native.string == state.text
                && native.renderPoolKey?.fontSize == state.fontSize
        }
        let updatedKey = try #require(native.renderPoolKey)
        #expect(updatedKey != originalKey)
        #expect(updatedKey.text == state.text)
        #expect(updatedKey.fontSize == 19)
        #expect(native.renderedAttributed?.string == state.text)

        // Inject just a passive pool, not the application's shared container.
        // SwiftUI's real dismantle callback must return this exact view.
        let pool = RenderedTextViewPool()
        native.renderPool = pool
        state.visible = false
        try await wait(host, window) {
            native.superview == nil && native.window == nil && pool.occupancy.views == 1
        }
        #expect(pool.dequeue(key: originalKey) == nil)
        #expect(pool.dequeue(key: updatedKey) === native)
        #expect(pool.occupancy.views == 0)
        #expect(pool.occupancy.profiles == 0)
        #expect(pool.occupancy.orderedProfiles == 0)
        #expect(!FileManager.default.fileExists(atPath: fixtureRoot))
    }

    private func textView(in view: NSView) -> PathClickTextView? {
        if let text = view as? PathClickTextView { return text }
        for subview in view.subviews {
            if let text = textView(in: subview) { return text }
        }
        return nil
    }

    private func wait(_ host: NSView, _ window: NSWindow, until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed(), ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(observed(), "The native pool-profile lifecycle receipt did not arrive")
    }
}
