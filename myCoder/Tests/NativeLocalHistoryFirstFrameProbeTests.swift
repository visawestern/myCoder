import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Measures when the latest row intersects the mounted chat viewport.
/// This is layout visibility, not a compositor frame or a click-to-paint
/// duration. No app selection, client refresh or provider is used.
@MainActor
@Suite("Native local history first visible frame", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_HISTORY_FIRST_FRAME"] == "1"))
struct NativeLocalHistoryFirstFrameProbeTests {
    private final class Geometry {
        var bodyEvaluations = 0
        var frames: [String: CGRect] = [:]
    }

    @Test("Record first viewport-visible latest row separately from navigator completion")
    func compareShortAndLongLocalHistory() async throws {
        let root = try NativeMountedQATestHost.requireIsolated()
        try #require(TestRunDetector.isRunningTests)

        // Both modes use the same checkout and SQL tail. This comparison
        // isolates deferring navigators, not the earlier SQL change.
        let variants = [(11, false), (4_000, true), (11, true), (4_000, false)]
        for sample in 1...3 {
            let order = sample.isMultiple(of: 2) ? Array(variants.reversed()) : variants
            for (rows, deferred) in order {
                try await measure(rows: rows, deferred: deferred, sample: sample, fixtureRoot: root)
            }
        }
    }

    /// - Input: row count, navigator mode, sample number and the checked QA root.
    /// - Output: two monotonic durations and the sample identity in the test log.
    /// - What: drives real AppKit layout without selecting a live session or using a provider.
    /// - Dependencies: ChatPanelView, ChatRowFrameKey, ChatScrollBridge, MessageStore.
    private func measure(rows: Int, deferred: Bool, sample: Int, fixtureRoot: URL) async throws {
        let home = fixtureRoot.appendingPathComponent("local-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: home) }
            catch { Issue.record("Could not remove synthetic history fixture: \(error)") }
        }
        let defaults = TestDefaults("native-local-history-first-frame")
        defer { defaults.removeDomain() }
        let database = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: home)
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        try #require(database.isInMemory && DatabaseManager.shared.isInMemory)
        try #require(state.selectedSession == nil && state.selectedWorkspace == nil && !state.serverConnected)
        try #require(state.pendingSpecNodePrompt == nil)
        let store = MessageStore(bridge: bridge)
        let session = UUID().uuidString
        let latest = "\(session)-\(rows - 1)"
        try seed(rows: rows, session: session, database: database)

        let geometry = Geometry()
        let panel = ChatPanelView(messageStore: store) { _ in geometry.bodyEvaluations += 1 }
            .onPreferenceChange(ChatRowFrameKey.self) { frames in geometry.frames = frames }
            .environmentObject(state)
            .environment(state.environment)
            .environment(state.uiServices)
        _ = NSApplication.shared
        let frame = NSRect(x: -19000, y: -19000, width: 900, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: panel)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }

        let mountDeadline = ContinuousClock.now + .seconds(4)
        while geometry.bodyEvaluations == 0 && ContinuousClock.now < mountDeadline {
            try await layoutTick(window)
        }
        try #require(geometry.bodyEvaluations > 0 && store.currentSessionID == nil)
        try #require(geometry.frames[latest] == nil, "The latest row must not be visible before the read")
        let start = ContinuousClock.now
        store.loadFromDatabase(sessionId: session, limit: ChatWindowLogic.initialTail, deferNavigator: deferred)
        var firstRow: Duration?
        var navigator: Duration?
        // Watchdog only: no asserted duration or minimum improvement.
        let deadline = start + .seconds(20)
        while (firstRow == nil || navigator == nil) && ContinuousClock.now < deadline {
            if navigator == nil, store.presentedNavigatorIndex.count == rows,
               store.presentedNavigatorIndex.last?.id == latest {
                navigator = start.duration(to: .now)
            }
            if firstRow == nil, rowIntersectsViewport(geometry.frames[latest], in: window) {
                firstRow = start.duration(to: .now)
            }
            if firstRow == nil || navigator == nil {
                try await layoutTick(window)
            }
        }
        let visible = try #require(firstRow, "The newest row must intersect this fixture's actual chat viewport")
        let ready = try #require(navigator, "The real navigator must contain all of this chat's user rows")
        try #require(state.selectedSession == nil && state.selectedWorkspace == nil && !state.serverConnected)
        #expect(store.messages.last?.id == latest)
        print("P01 history viewport sample=\(sample) rows=\(rows) deferred=\(deferred) " +
              "first_visible_ms=\(milliseconds(visible)) navigator_complete_ms=\(milliseconds(ready))")
    }

    /// - Input: native chat row frame and the sole fixture window.
    /// - Output: whether the actual row intersects the live AppKit clip.
    /// - What: rejects unrelated or unbound scroll views and non-layout placeholders.
    /// - Dependencies: ChatScrollBridge and production content-space row geometry.
    private func rowIntersectsViewport(_ frame: CGRect?, in window: NSWindow) -> Bool {
        let bridge = ChatScrollBridge.shared
        guard let scroll = bridge.scrollView, scroll.window === window,
              let frame, frame.height > 0, frame.minY.isFinite, frame.maxY.isFinite else { return false }
        let viewport = bridge.snapshot(for: scroll)
        return viewport.viewportHeight > 0 && frame.maxY > viewport.offsetY
            && frame.minY < viewport.offsetY + viewport.viewportHeight
    }

    private func layoutTick(_ window: NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(4))
    }

    private func seed(rows: Int, session: String, database: DatabaseManager) throws {
        try database.insertProject(id: "fixture", name: "Fixture", path: "/synthetic-history")
        try database.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: "")
        try database.inTransaction {
            for index in 0..<rows {
                try database.insertMessage(id: "\(session)-\(index)", sessionId: session, role: "user",
                                           content: "Fictional history question \(index) with ordinary text.",
                                           isFinished: true)
            }
        }
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }
}
