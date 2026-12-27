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
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment)
        let scrollBridge = state.environment.chatScrollBridge
        try #require(scrollBridge !== ChatScrollBridge.shared)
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
            if firstRow == nil, rowIntersectsViewport(geometry.frames[latest], using: scrollBridge, in: window) {
                firstRow = start.duration(to: .now)
            }
            if firstRow == nil || navigator == nil {
                try await layoutTick(window)
            }
        }
        let visible = try #require(firstRow, "The newest row must intersect this fixture's actual chat viewport")
        let ready = try #require(navigator, "The real navigator must contain all of this chat's user rows")
        try #require(state.selectedSession == nil && state.selectedWorkspace == nil && !state.serverConnected)
        try #require(scrollBridge.scrollView?.window === window, "Timing belongs to this fixture's own native reader")
        #expect(store.messages.last?.id == latest)
        print("P01 history viewport sample=\(sample) rows=\(rows) deferred=\(deferred) " +
              "first_visible_ms=\(milliseconds(visible)) navigator_complete_ms=\(milliseconds(ready))")
    }

    /// - Input: native row frame, the fixture's own workspace reader and its window.
    /// - Output: whether the actual row intersects that reader's AppKit clip.
    /// - What: rejects diagnostic fallbacks, unrelated mounts and non-layout placeholders.
    /// - Dependencies: ChatScrollBridge and production content-space row geometry.
    private func rowIntersectsViewport(_ frame: CGRect?, using bridge: ChatScrollBridge, in window: NSWindow) -> Bool {
        guard bridge !== ChatScrollBridge.shared, let scroll = bridge.scrollView,
              scroll.window === window, scroll.contentView.window === window,
              scroll.documentView?.window === window else { return false }
        let viewport = bridge.snapshot(for: scroll)
        return LocalHistoryProbeFixture.intersectsVerticalViewport(
            row: frame, offsetY: viewport.offsetY, viewportHeight: viewport.viewportHeight
        )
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
                                           content: LocalHistoryProbeFixture.rowText(session: session, index: index),
                                           isFinished: true)
            }
        }
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }
}


/// Test measurement inputs only. No application, storage or system profile.
private enum LocalHistoryProbeFixture {
    /// A distinct but equal-length plain-text body for each sample and row.
    /// The render/height caches are keyed by text, not the session's message ID.
    static func rowText(session: String, index: Int) -> String {
        let digits = String(index)
        let ordinal = String(repeating: "0", count: max(0, 6 - digits.count)) + digits
        return "Fictional history question \(ordinal) in fixture \(session) with ordinary text."
    }

    /// Positive-area row and finite, positive-height vertical clip interval.
    /// This deliberately checks only the vertical intersection used by the
    /// chat probe; it is not a physical-pixel or compositor visibility test.
    static func intersectsVerticalViewport(
        row: CGRect?, offsetY: CGFloat, viewportHeight: CGFloat
    ) -> Bool {
        guard let row, row.origin.x.isFinite, row.origin.y.isFinite,
              row.size.width.isFinite, row.size.height.isFinite,
              row.size.width > 0, row.size.height > 0,
              row.minX.isFinite, row.maxX.isFinite, row.minY.isFinite, row.maxY.isFinite,
              row.maxX > row.minX, row.maxY > row.minY,
              offsetY.isFinite, viewportHeight.isFinite, viewportHeight > 0 else {
            return false
        }
        let endY = offsetY + viewportHeight
        guard endY.isFinite, endY > offsetY else { return false }
        return row.maxY > offsetY && row.minY < endY
    }
}

@Suite("Local history probe measurement inputs")
struct LocalHistoryProbeMeasurementTests {
    @Test("Cold fixtures do not reuse text render keys or gain longer rows")
    func equalLengthDistinctBodies() {
        // Fixed-length stand-ins; the real samples use fresh UUID strings.
        let firstSession = "00000000-0000-0000-0000-000000000001"
        let nextSession = "00000000-0000-0000-0000-000000000002"
        let texts = [firstSession, nextSession].flatMap { session in
            [0, 10, 3999].map { LocalHistoryProbeFixture.rowText(session: session, index: $0) }
        }
        let distinctTextCount = Set(texts).count
        let distinctByteLengths = Set(texts.map { $0.utf8.count }).count
        #expect(distinctTextCount == 6)
        #expect(distinctByteLengths == 1)
    }

    @Test("Viewport evidence requires positive-area geometry and real overlap")
    func rejectsInvalidOrNonIntersectingGeometry() {
        let row = CGRect(x: 0, y: 40, width: 120, height: 20)
        func intersects(_ candidate: CGRect?, _ offset: CGFloat, _ height: CGFloat) -> Bool {
            LocalHistoryProbeFixture.intersectsVerticalViewport(
                row: candidate, offsetY: offset, viewportHeight: height
            )
        }
        #expect(intersects(row, 50, 30))
        #expect(!intersects(row, 60, 30))
        #expect(!intersects(row, 0, 40))
        #expect(!intersects(nil, 50, 30))
        #expect(!intersects(CGRect(x: 0, y: 40, width: 0, height: 20), 50, 30))
        #expect(!intersects(CGRect(x: 0, y: 40, width: 120, height: 0), 50, 30))
        #expect(!intersects(CGRect(x: 0, y: CGFloat.infinity, width: 120, height: 20), 50, 30))
        #expect(!intersects(row, 50, 0))
        #expect(!intersects(row, .infinity, 30))
        #expect(!intersects(row, 50, .infinity))
        #expect(!intersects(row, .greatestFiniteMagnitude, .greatestFiniteMagnitude))

        // Even finite positive lengths can round to zero at a large origin.
        // Every fixture would satisfy the old vertical overlap comparison.
        let huge: CGFloat = 1e20
        let straddling = CGRect(x: 0, y: huge / 2, width: 120, height: huge)
        let roundedY = CGRect(x: 0, y: huge, width: 120, height: 1)
        let roundedX = CGRect(x: huge, y: 40, width: 1, height: 20)
        #expect(huge + 1 == huge)
        #expect(straddling.minY < huge && straddling.maxY > huge)
        #expect(roundedY.maxY == roundedY.minY)
        #expect(roundedX.maxX == roundedX.minX)
        #expect(!intersects(straddling, huge, 1))
        #expect(!intersects(roundedY, huge / 2, huge))
        #expect(!intersects(roundedX, 50, 30))
    }
}
