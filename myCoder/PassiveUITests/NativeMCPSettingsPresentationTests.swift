import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Offscreen MCP settings first presentation", .serialized, .timeLimit(.minutes(1)))
struct NativeMCPSettingsPresentationTests {
    @Test("The real settings shell and cards lay out before suspended synthetic probes; refresh alone restarts them",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_MCP_SETTINGS"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
    func mountedFirstPaintAndCoalescing() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let snapshotGate = SuspendedFixtureGate()
        let catalogGate = SuspendedFixtureGate()
        let probe = FixtureDependencyBatch()
        let capture = Capture()
        let tabs = Tabs()
        let fixture = MCPSettingsFixture(
            home: URL(fileURLWithPath: "/synthetic-do-not-access/mcp"),
            session: MCPSettingsDependencySession(),
            loadSnapshot: {
                await snapshotGate.wait()
                return MCPSettingsSnapshot(servers: [], installed: [], records: [:])
            },
            loadCatalog: {
                await catalogGate.wait()
                return AgentResourceCatalogDocument(version: 1, updatedAt: "fixture", skills: [], mcpServers: [
                    CatalogMCPServerItem(id: "first", name: "First fixture", description: "Synthetic", category: "local",
                                         requires: ["node", "python", "node"]),
                    CatalogMCPServerItem(id: "second", name: "Second fixture", description: "Synthetic", category: "local",
                                         requires: ["python"])
                ])
            },
            resolve: { names in await probe.resolve(names) },
            present: { stage, size, present in
                if present { capture.frames[stage] = size } else { capture.frames[stage] = nil }
            },
            query: { value in capture.query = value },
            refresh: { value in capture.refresh = value }
        )
        let window = try mount(Root(tabs: tabs, fixture: fixture))
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            Task {
                await snapshotGate.release()
                await catalogGate.release()
                await probe.release()
            }
        }

        try await wait("shell/search/spinner while snapshot source is suspended", window: window) {
            capture.has(.shell) && capture.has(.search) && capture.has(.snapshotLoading)
        }
        let count1 = await probe.count()
        #expect(count1 == 0)
        await snapshotGate.release()
        try await wait("catalog spinner while synthetic catalog is suspended", window: window) {
            capture.has(.catalogLoading)
        }
        #expect(!capture.has(.card("first")) && !capture.has(.card("second")))
        let count2 = await probe.count()
        #expect(count2 == 0)
        await catalogGate.release()
        try await wait("both actual cards before unresolved dependency checks", window: window) {
            let calls = await probe.calls
            return capture.has(.card("first")) && capture.has(.card("second")) && calls.count == 1
        }
        #expect(!capture.has(.dependency("first")) && !capture.has(.dependency("second")))
        let calls3 = await probe.calls
        #expect(calls3 == [["node", "python"]])

        let query = try #require(capture.query)
        query.wrappedValue = "Second"
        try await wait("real search leaves the second card", window: window) {
            capture.has(.card("second")) && !capture.has(.card("first"))
        }
        let count4 = await probe.count()
        #expect(count4 == 1)

        tabs.showMCP = false
        try await wait("settings tab removed while its dependency batch remains in flight", window: window) {
            !capture.has(.shell)
        }
        tabs.showMCP = true
        try await wait("return to the actual settings tab", window: window) {
            capture.has(.shell) && capture.has(.card("first")) && capture.has(.card("second"))
        }
        let count5 = await probe.count()
        #expect(count5 == 1)
        await probe.release()
        try await wait("the original shared batch publishes both dependency hints", window: window) {
            capture.has(.dependency("first")) && capture.has(.dependency("second"))
        }
        let calls6 = await probe.calls
        #expect(calls6 == [["node", "python"]])

        tabs.showMCP = false
        try await wait("leave completed settings", window: window) { !capture.has(.shell) }
        tabs.showMCP = true
        try await wait("cached checks survive view remount", window: window) {
            capture.has(.dependency("first")) && capture.has(.dependency("second"))
        }
        let count7 = await probe.count()
        #expect(count7 == 1)
        let action = try #require(capture.refresh)
        action.trigger()
        try await wait("explicit refresh requests precisely one new synthetic batch", window: window) {
            let calls = await probe.calls
            return calls.count == 2 && capture.has(.dependency("first")) && capture.has(.dependency("second"))
        }
        let calls8 = await probe.calls
        #expect(calls8 == [["node", "python"], ["node", "python"]])
        #expect(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow)
    }

    @MainActor @Observable fileprivate final class Tabs {
        var showMCP = true
    }

    private struct Root: View {
        let tabs: Tabs
        let fixture: MCPSettingsFixture
        var body: some View {
            ScrollView {
                if tabs.showMCP {
                    MCPServersSettingsView(fixture: fixture).frame(width: 700)
                } else { Text("Synthetic other tab") }
            }
        }
    }

    @MainActor private final class Capture {
        var frames: [MCPSettingsFixtureStage: CGSize] = [:]
        var query: Binding<String>?
        var refresh: PrimitiveButtonStyleConfiguration?

        func has(_ stage: MCPSettingsFixtureStage) -> Bool {
            guard let size = frames[stage] else { return false }
            return size.width > 0 && size.height > 0
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// - Input: the actual isolated settings view.
    /// - Output: alpha-zero native layout away from every screen, never key.
    /// - What: no real focus, clipboard, key events, provider, user data, or installed server.
    /// - Dependencies: native SwiftUI hosting and verified AppKit geometry.
    private func mount(_ root: Root) throws -> NSWindow {
        let screens = NSScreen.screens
        let location = NSPoint(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                               y: (screens.map(\.frame.minY).min() ?? 0) - 20_000)
        let frame = NSRect(origin: location, size: NSSize(width: 740, height: 820))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        guard screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            window.contentView = nil
            window.close()
            throw FixtureError.visible
        }
        window.orderBack(nil)
        guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
              screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            throw FixtureError.visible
        }
        return window
    }

    private enum FixtureError: Error { case visible }

    /// - Input: exact bounded phase of synthetic native presentation.
    /// - Output: its actual observation or a labelled failure.
    /// - What: drives only the alpha-zero local host's layout.
    /// - Dependencies: ContinuousClock and native view observation.
    private func wait(_ phase: String, window: NSWindow, until ready: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if await ready() { return }
        } while ContinuousClock.now < end
        let reached = await ready()
        try #require(reached, "MCP stage: \(phase)")
    }
}

private actor SuspendedFixtureGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !released { await withCheckedContinuation { waiters.append($0) } }
    }

    func release() {
        released = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

private actor FixtureDependencyBatch {
    private(set) var calls: [[String]] = []
    private let gate = SuspendedFixtureGate()

    func resolve(_ names: [String]) async -> MCPSettingsDependencySession.Results {
        calls.append(names)
        await gate.wait()
        return Dictionary(uniqueKeysWithValues: names.map {
            ($0, AgentDependencyResolver.CheckResult(requirement: $0, kind: .runtime(binary: $0, constraint: nil),
                                                     isSatisfied: true, detail: "Synthetic \($0)"))
        })
    }

    func count() -> Int { calls.count }

    func release() async { await gate.release() }
}
