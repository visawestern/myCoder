import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// An opt-in local *component* probe: real SQLite tail read followed by one
/// real selectable text leaf, not a chat feed, navigator, or app startup.
/// No user input, profile preferences, network, or active chat is involved.
@MainActor
@Suite("Local history tail to native text leaf", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_TEXT_LEAF"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeLocalHistoryTextLeafVisibilityTests {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    private static let width: CGFloat = 560

    @MainActor @Observable
    fileprivate final class Fixture {
        let projectRoot: String
        var text: String? = nil

        init(projectRoot: String) {
            self.projectRoot = projectRoot
        }
    }

    @Test("Measure actual local tail read and first observed native text layout")
    func observeLatestTextAfterTailRead() async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "Native offscreen layout needs WindowServer")

        // Counterbalance the sample order; each sample uses distinct but
        // equal-length text and its own in-memory database.
        for round in 1...3 {
            let sizes = round.isMultiple(of: 2) ? [4_000, 11] : [11, 4_000]
            for rows in sizes {
                try await measure(rows: rows, round: round)
            }
        }
    }

    private func measure(rows: Int, round: Int) async throws {
        let session = UUID().uuidString
        // No directory is created. Plain fictional words may only be checked
        // as possible relative paths under this explicit absent fixture root,
        // never the caller's working directory or home.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-history-leaf-\(session)", isDirectory: true)
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let database = DatabaseManager.createInMemory()
        let isPrivate = database.isInMemory && database.dbPath == ":memory:"
        try #require(isPrivate)
        _ = try #require(database.startupReadReceipt)
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        try seed(rows: rows, session: session, root: root, database: database)

        let fixture = Fixture(projectRoot: root.path)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        // Settle the empty native host before starting the component timer.
        try await Task.sleep(for: .milliseconds(15))
        mount.host.layoutSubtreeIfNeeded()
        mount.window.displayIfNeeded()
        let mounted = mount.host.window === mount.window && positiveArea(mount.host.bounds)
        try #require(mounted)
        let empty = textViews(in: mount.host).isEmpty
        try #require(empty, "There must be no pre-rendered text leaf")

        let expectedID = "\(session)-\(rows - 1)"
        let expectedText = rowText(session: session, index: rows - 1)
        let marker = rowMarker(index: rows - 1)
        let start = ContinuousClock.now
        let tail = bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let readEnd = ContinuousClock.now
        let latest = try #require(tail.last)
        let isLatest = latest.id == expectedID && latest.content == expectedText
        try #require(isLatest)
        #expect(tail.count == min(rows, ChatWindowLogic.initialTail))
        let reveal = ContinuousClock.now
        fixture.text = latest.content

        let deadline = reveal + .seconds(4)
        var observed: ContinuousClock.Instant?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if hasVisibleMarker(expectedText: expectedText, marker: marker, mount: mount) {
                observed = ContinuousClock.now
                break
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        let first = try #require(observed, "The expected latest text and a positive glyph rectangle must enter the fixed clip")
        // Neither a geometry-only placeholder nor an old row may satisfy the
        // observation. The entire actual text storage is checked by the probe.
        #expect(!FileManager.default.fileExists(atPath: root.path))
        print("P01 text_leaf round=\(round) rows=\(rows) tail_count=\(tail.count) " +
              "read_ms=\(milliseconds(start.duration(to: readEnd))) " +
              "layout_observed_ms=\(milliseconds(reveal.duration(to: first))) " +
              "total_observed_ms=\(milliseconds(start.duration(to: first)))")
    }

    private func rowMarker(index: Int) -> String {
        let digits = String(index)
        let ordinal = String(repeating: "0", count: max(0, 6 - digits.count)) + digits
        return "Record \(ordinal)"
    }

    private func rowText(session: String, index: Int) -> String {
        "\(rowMarker(index: index)) fixture \(session) ordinary synthetic history question."
    }

    private func seed(rows: Int, session: String, root: URL, database: DatabaseManager) throws {
        try database.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try database.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        try database.inTransaction {
            for index in 0..<rows {
                try database.insertMessage(id: "\(session)-\(index)", sessionId: session,
                                           role: "user", content: rowText(session: session, index: index),
                                           isFinished: true)
            }
        }
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func hasVisibleMarker(expectedText: String, marker: String, mount: Mount) -> Bool {
        let views = textViews(in: mount.host)
        guard views.count == 1, let view = views.first,
              view.window === mount.window, !view.isHiddenOrHasHiddenAncestor,
              let storage = view.textStorage, storage.string == expectedText,
              let container = view.textContainer, let layout = view.layoutManager else { return false }

        let characterRange = (storage.string as NSString).range(of: marker)
        guard characterRange.location != NSNotFound, characterRange.length > 0 else { return false }
        // Study real TextKit layout attached to the actual production view.
        // This is observed layout intersection, not compositor paint.
        let glyphRange = layout.glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return false }
        let inContainer = layout.boundingRect(forGlyphRange: glyphRange, in: container)
        let origin = view.textContainerOrigin
        let inView = inContainer.offsetBy(dx: origin.x, dy: origin.y)
        guard positiveArea(inView), positiveArea(view.visibleRect) else { return false }
        let visible = inView.intersection(view.visibleRect)
        guard positiveArea(visible) else { return false }
        let inHost = view.convert(visible, to: mount.host)
        return positiveArea(inHost.intersection(mount.host.bounds))
    }

    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.minX.isFinite && rect.maxX.isFinite
            && rect.minY.isFinite && rect.maxY.isFinite
            && rect.maxX > rect.minX && rect.maxY > rect.minY
    }

    private func milliseconds(_ value: Duration) -> Double {
        let parts = value.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }

    private struct Content: View {
        @Bindable var fixture: Fixture

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                if let text = fixture.text {
                    SelectableMarkdownTextView(
                        text: text, fontSize: 14, projectRoot: fixture.projectRoot,
                        appearance: NativeLocalHistoryTextLeafVisibilityTests.appearance
                    )
                    .frame(width: NativeLocalHistoryTextLeafVisibilityTests.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(NativeLocalHistoryTextLeafVisibilityTests.appearance.color(\.surface))
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            let frame = NSRect(x: 0, y: 0, width: 640, height: 360)
            host = NSHostingView(rootView: root)
            host.frame = frame
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
