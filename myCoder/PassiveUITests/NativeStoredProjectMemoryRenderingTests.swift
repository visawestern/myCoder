import AppKit
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderUI

/// Actual passive stored-memory row/content rendering on fictional projected
/// metadata. No AppState, database, user profile, active read action or focus.
@MainActor
@Suite("Standalone stored project memory rendering", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_STORED_PROJECT_MEMORY"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeStoredProjectMemoryRenderingTests {
    private static let palette = StoredProjectMemoryPalette(
        textPrimary: .white, textSecondary: .gray, textMuted: .gray
    )
    private static let width: CGFloat = 280

    @Test("Actual memory labels distinguish existing source metadata and unknown outcome in two languages")
    func localizedLabels() {
        let missing = row(preview: nil)
        let english = StoredProjectMemoryLabels(row: missing, language: .english)
        let russian = StoredProjectMemoryLabels(row: missing, language: .russian)
        #expect(english.category == "Stored category: Not recorded")
        #expect(english.sourceRole == "Existing stored source message role: Not recorded")
        #expect(english.sourceTime == "Existing stored source message time (UTC): Not recorded")
        #expect(english.verifiedOutcome == "Verified outcome: Not recorded")
        #expect(russian.sourceRole == "Роль существующего сохранённого сообщения-источника: Не указано")
        #expect(russian.verifiedOutcome == "Подтверждённый исход: Не указано")
        let known = StoredProjectMemoryLabels(row: row(preview: "Synthetic memory", known: true), language: .english)
        #expect(known.sourceRole == "Existing stored source message role: User message")
        #expect(known.sourceTime.hasSuffix("2024-01-01T00:00:00Z"))
        #expect(known.createdTime.hasSuffix("2024-01-01T00:01:00Z"))
        #expect(known.verifiedOutcome == english.verifiedOutcome)
        let note = StoredProjectMemoryLabels.provenanceNote(language: .english)
        #expect(note.contains("may have changed") && note.contains("author") && note.contains("use in a request"))
    }

    @Test("The mounted real row limits ordinary multiline preview to six lines")
    func boundedRow() async throws {
        try requireSyntheticHost()
        let short = row(preview: "one line")
        let fixture = Fixture(sample: .row(short))
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let initial = try await measure(fixture, mount: mount)
        let sixLines = (1...6).map { "line \($0)" }.joined(separator: "\n")
        fixture.present(.row(row(preview: sixLines)))
        let six = try await measure(fixture, mount: mount)
        #expect(six.height > initial.height + 30)
        let twelveLines = sixLines + "\n" + sixLines
        fixture.present(.row(row(preview: twelveLines)))
        let twelve = try await measure(fixture, mount: mount)
        #expect(abs(twelve.height - six.height) <= 1, "Actual preview remains at six lines")
        fixture.present(.row(short))
        let restored = try await measure(fixture, mount: mount)
        #expect(abs(restored.height - initial.height) <= 1)
    }

    @Test("Mounted actual memory content bounds the scroll area for 50 supplied records")
    func boundedMemory() async throws {
        try requireSyntheticHost()
        let fixture = Fixture(sample: .journal([], earlier: false, omitted: false))
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let emptySize = try await measure(fixture, mount: mount)
        #expect(scrollViews(in: mount.host).isEmpty)
        let records = (0..<50).map { index in
            row(id: Int64(index), preview: "Synthetic record \(index)", known: true)
        }
        fixture.present(.journal(records, earlier: true, omitted: true))
        let full = try await measure(fixture, mount: mount)
        let scroll = try #require(scrollViews(in: mount.host).first)
        #expect(scroll.contentView.bounds.height <= 221)
        #expect(scroll.contentView.bounds.height > 20)
        #expect(full.height > emptySize.height + 50 && full.height < 500)
        fixture.present(.journal([], earlier: false, omitted: false))
        let restored = try await measure(fixture, mount: mount)
        #expect(abs(restored.height - emptySize.height) <= 1)
    }

    /// - Input: fictional already projected memory. - Output: one supplied passive row.
    /// - What: no database or source material. - Dependencies: value fixture.
    private func row(id: Int64 = 1, preview: String?, known: Bool = false) -> PassiveStoredProjectMemory.Row {
        .init(id: id, recordedKind: known ? .fact : nil, preview: preview, previewTruncated: false,
              sourceMessageID: "fictional-message", sourceRole: known ? .user : nil,
              sourceMessageUTC: known ? "2024-01-01T00:00:00Z" : nil,
              recordedCreatedUTC: known ? "2024-01-01T00:01:00Z" : nil, recordedUpdatedUTC: nil)
    }

    private func requireSyntheticHost() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
    }

    private func scrollViews(in node: NSView) -> [NSScrollView] {
        (node as? NSScrollView).map { [$0] } ?? node.subviews.flatMap { scrollViews(in: $0) }
    }

    fileprivate enum Sample {
        case row(PassiveStoredProjectMemory.Row)
        case journal([PassiveStoredProjectMemory.Row], earlier: Bool, omitted: Bool)
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        var sample: Sample
        var revision = 0
        var sizes: [Int: CGSize] = [:]
        init(sample: Sample) { self.sample = sample }
        func present(_ sample: Sample) {
            self.sample = sample
            revision += 1
        }
        var size: CGSize? { sizes[revision] }
    }

    private struct Content: View {
        @Bindable var fixture: Fixture

        @ViewBuilder
        private var content: some View {
            switch fixture.sample {
            case .row(let row):
                StoredProjectMemoryRow(row: row, language: .english, palette: NativeStoredProjectMemoryRenderingTests.palette)
            case .journal(let rows, let earlier, let omitted):
                StoredProjectMemoryContent(rows: rows, hasEarlierRecords: earlier, hasOmittedInvalidSources: omitted,
                    language: .english, palette: NativeStoredProjectMemoryRenderingTests.palette)
            }
        }

        var body: some View {
            let revision = fixture.revision
            VStack(alignment: .leading, spacing: 0) {
                content
                    .frame(width: NativeStoredProjectMemoryRenderingTests.width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        fixture.sizes[revision] = size
                    }
                    .id(revision)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.black)
            .environment(\.interfaceFontScale, 1)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func measure(_ fixture: Fixture, mount: Mount) async throws -> CGSize {
        try #require(mount.host.window === mount.window)
        let deadline = ContinuousClock.now + .seconds(3)
        var last: CGSize?
        var stable = 0
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let size = fixture.size, abs(size.width - Self.width) <= 1, size.height > 4 {
                stable = last.map { abs($0.height - size.height) <= 1 } == true ? stable + 1 : 1
                last = size
                if stable >= 3 { return size }
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        throw MemoryGeometryError.unstable
    }

    private enum MemoryGeometryError: Error { case unstable }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 540, height: 600)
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
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
