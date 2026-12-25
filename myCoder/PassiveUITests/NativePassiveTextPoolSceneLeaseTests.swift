import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor @Observable
fileprivate final class NativePassiveSceneLeaseFixtureState {
    var visible = true
}

/// Real mounted passive scope and native text leaf. No AppState, provider, DB,
/// profile, focus change, window registration or active application commands.
@MainActor
@Suite("Native passive scene pool lease", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveTextPoolSceneLeaseTests {
    @MainActor
    private struct Fixture: View {
        let state: NativePassiveSceneLeaseFixtureState
        let pool: RenderedTextViewPool
        let root: String

        var body: some View {
            Group {
                if state.visible {
                    SelectableMarkdownTextView(
                        text: "Same synthetic scene text.",
                        fontSize: 14,
                        textColor: Color.black,
                        projectRoot: root,
                        isLightInterface: true,
                        appearance: PassiveRenderAppearance(theme: .paper, language: .english)
                    )
                    .frame(width: 320)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Color.clear
                }
            }
            .frame(width: 360, height: 180)
            .modifier(WorkspaceSidebarSceneScope(pool: pool))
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

        init<V: View>(_ content: V, index: Int) {
            let frame = NSRect(x: -19000 - CGFloat(index) * 500, y: -19000, width: 360, height: 180)
            host = NSHostingView(rootView: content)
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

    @Test("Destroying one mounted passive scene retires only its cache and denies late detach")
    func destroyedMountedScene() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let pool = RenderedTextViewPool()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-scene-lease-\(UUID().uuidString)").path
        try #require(!FileManager.default.fileExists(atPath: root))
        let first = NativePassiveSceneLeaseFixtureState(), second = NativePassiveSceneLeaseFixtureState()
        var a: Mount? = Mount(Fixture(state: first, pool: pool, root: root), index: 0)
        let b = Mount(Fixture(state: second, pool: pool, root: root), index: 1)
        defer { a?.close(); b.close() }

        try await wait({ [a, b].compactMap { $0 } }) {
            guard let a else { return false }
            return textView(in: a.host)?.renderPoolReturnAuthorization != nil
                && textView(in: b.host)?.renderPoolReturnAuthorization != nil
        }
        let aNativeCandidate = a.flatMap { textView(in: $0.host) }
        let aNative = try #require(aNativeCandidate)
        let bNative = try #require(textView(in: b.host))
        let aAuthorization = try #require(aNative.renderPoolReturnAuthorization)
        let bAuthorization = try #require(bNative.renderPoolReturnAuthorization)
        let aOwner = aAuthorization.ownerID
        let bOwner = bAuthorization.ownerID
        #expect(aOwner != bOwner)
        let aKey = try #require(aNative.renderPoolKey)
        let bKey = try #require(bNative.renderPoolKey)
        #expect(aKey == bKey)

        // The real production dismantle now uses the scoped authorization.
        // Inject just the passive pool, avoiding live AppUIServices.
        aNative.renderPool = pool
        bNative.renderPool = pool
        first.visible = false
        second.visible = false
        try await wait({ [a, b].compactMap { $0 } }) {
            pool.occupancy(owner: aOwner).views == 1 && pool.occupancy(owner: bOwner).views == 1
        }

        // Removing individual rows must not retire a still-mounted scene.
        #expect(pool.occupancy.views == 2)
        a?.close()
        a = nil
        try await wait({ [b] }) {
            pool.occupancy(owner: aOwner).views == 0
        }
        #expect(pool.occupancy(owner: aOwner).profiles == 0)
        #expect(pool.occupancy(owner: aOwner).orderedProfiles == 0)
        #expect(pool.occupancy(owner: bOwner).views == 1)
        let returns = pool.returns
        pool.enqueue(aNative, key: aKey, authorization: aAuthorization)
        #expect(pool.returns == returns)
        #expect(pool.occupancy(owner: aOwner).views == 0)
        let reused = pool.dequeue(key: bKey, authorization: bAuthorization)
        #expect(reused === bNative)
        #expect(!FileManager.default.fileExists(atPath: root))
    }

    private func textView(in view: NSView) -> PathClickTextView? {
        if let text = view as? PathClickTextView { return text }
        for subview in view.subviews {
            if let text = textView(in: subview) { return text }
        }
        return nil
    }

    private func wait(_ mounts: () -> [Mount], until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed(), ContinuousClock.now < deadline {
            for mount in mounts() {
                mount.host.layoutSubtreeIfNeeded()
                mount.window.displayIfNeeded()
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(observed(), "The scoped native lease lifetime did not settle")
    }
}
