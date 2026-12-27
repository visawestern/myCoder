import AppKit
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderUI

/// Actual passive journal row/content rendering on fictional projected
/// metadata. No AppState, database, user profile, active read action or focus.
@MainActor
@Suite("Standalone recorded file journal rendering", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_RECORDED_FILE_JOURNAL"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeRecordedFileJournalRenderingTests {
    private static let palette = RecordedFileJournalPalette(
        textPrimary: .white, textSecondary: .gray, textMuted: .gray
    )
    private static let width: CGFloat = 280

    @Test("Actual recorded labels preserve unknown values and explicit UTC in two languages")
    func localizedLabels() {
        let missing = row(path: "docs/example.md", time: nil, message: nil)
        let english = RecordedFileJournalRowLabels(row: missing, language: .english)
        let russian = RecordedFileJournalRowLabels(row: missing, language: .russian)
        #expect(english.operation == "Recorded file edit")
        #expect(english.path == "docs/example.md")
        #expect(english.time == "Journal entry created (UTC): Not recorded")
        #expect(english.message == "Recorded same-chat message ID: Not recorded")
        #expect(english.sourceRole == "Existing stored source message role: Not recorded")
        #expect(english.sourceTime == "Existing stored source message time (UTC): Not recorded")
        #expect(russian.operation == "Записанная операция изменения файла")
        #expect(russian.time == "Время создания записи журнала (UTC): Не указано")
        #expect(russian.message == "Записанный ID сообщения этого чата: Не указано")
        #expect(russian.sourceRole == "Роль существующего сохранённого сообщения-источника: Не указано")
        #expect(russian.sourceTime == "Время существующего сохранённого сообщения-источника (UTC): Не указано")
        let dated = row(path: "src/example.swift", time: "2024-01-01T00:00:00Z", message: "fictional-message")
        let known = RecordedFileJournalRowLabels(row: dated, language: .english)
        #expect(known.time.hasSuffix("2024-01-01T00:00:00Z"))
        #expect(known.message.hasSuffix("fictional-message"))
    }

    @Test("Stored undo flag is a captured database fact, with no inferred permission or outcome")
    func localizedStoredUndoFlag() {
        let values: [(flag: Bool?, en: String, ru: String)] = [
            (true, "1 (set)", "1 (установлен)"), (false, "0 (not set)", "0 (не установлен)"),
            (nil, "Not recorded", "Не указано")
        ]
        for value in values {
            let projected = row(path: "src/fictional.swift", time: "2024-01-01T00:00:00Z",
                                storedUndoFlag: value.flag)
            let english = RecordedFileJournalRowLabels(row: projected, language: .english)
            let russian = RecordedFileJournalRowLabels(row: projected, language: .russian)
            #expect(english.undoFlag == "Stored undo flag at read (not current availability, permission or result): " + value.en)
            #expect(russian.undoFlag ==
                "Флаг отмены в записи при чтении (не текущая доступность, разрешение или результат): " + value.ru)
            #expect(english.time == "Journal entry created (UTC): 2024-01-01T00:00:00Z")
            #expect(russian.time == "Время создания записи журнала (UTC): 2024-01-01T00:00:00Z")
        }
    }

    @Test("The source role and source UTC are separate from recorded file-operation metadata")
    func localizedSourceMetadata() {
        let roles: [(PassiveRecordedFileJournal.SourceRole, String, String)] = [
            (.user, "User message", "Сообщение пользователя"),
            (.assistant, "Assistant message", "Сообщение ассистента"),
            (.system, "System message", "Системное сообщение")
        ]
        for (role, englishRole, russianRole) in roles {
            let projected = PassiveRecordedFileJournal.Row(
                id: 1, operation: .edit, displayPath: "src/example.swift",
                recordedUTC: "2024-01-01T00:02:00Z", messageID: "fictional-source",
                sourceRole: role, sourceMessageUTC: "2024-01-01T00:01:00Z")
            let english = RecordedFileJournalRowLabels(row: projected, language: .english)
            let russian = RecordedFileJournalRowLabels(row: projected, language: .russian)
            #expect(english.operation == "Recorded file edit")
            #expect(english.time == "Journal entry created (UTC): 2024-01-01T00:02:00Z")
            #expect(english.sourceTime == "Existing stored source message time (UTC): 2024-01-01T00:01:00Z")
            #expect(english.sourceRole == "Existing stored source message role: " + englishRole)
            #expect(russian.sourceRole == "Роль существующего сохранённого сообщения-источника: " + russianRole)
            #expect(russian.sourceTime == "Время существующего сохранённого сообщения-источника (UTC): 2024-01-01T00:01:00Z")
        }
        let missing = PassiveRecordedFileJournal.Row(id: 2, operation: .write, displayPath: "src/example.swift",
            recordedUTC: nil, messageID: nil, sourceRole: .assistant, sourceMessageUTC: "2024-01-01T00:00:00Z")
        #expect(missing.sourceRole == nil && missing.sourceMessageUTC == nil)
    }

    @Test("Actual chronology labels distinguish a recorded zero, two sub-millisecond intervals and an unknown interval")
    func preciseIntervalLabels() throws {
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let intervals: [Double?] = [0, 1.0 / 8192, 1.0 / 4096, 2.5, nil]
        let recorded = intervals.map { interval in
            TurnRouteJournalEntry(id: UUID().uuidString, sessionID: "synthetic-intervals",
                role: .execution, assignment: .init(providerID: "fixture", modelID: "fixture"),
                startedAt: origin, finishedAt: interval.map { origin.addingTimeInterval($0) },
                inputArtifacts: [], error: interval == nil ? "Fictional untimed error" : nil)
        }
        let restored = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: JSONEncoder().encode(recorded))
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: "synthetic-intervals",
                                                                             entries: restored)
        let english = routes.records.map { RecordedChronologyRouteLabels(route: $0, terminal: true, language: .english) }
        let russian = routes.records.map { RecordedChronologyRouteLabels(route: $0, terminal: true, language: .russian) }
        let expectedEnglish: [String?] = [
            "Recorded wall interval: 0.000 s", "Recorded wall interval: 0.0001220703125 s",
            "Recorded wall interval: 0.000244140625 s", "Recorded wall interval: 2.500 s",
            "Recorded wall interval: Not recorded"
        ]
        let expectedRussian: [String?] = [
            "Интервал между записанными датами: 0.000 s",
            "Интервал между записанными датами: 0.0001220703125 s",
            "Интервал между записанными датами: 0.000244140625 s",
            "Интервал между записанными датами: 2.500 s",
            "Интервал между записанными датами: Не указано"
        ]
        #expect(english.map(\.interval) == expectedEnglish)
        #expect(russian.map(\.interval) == expectedRussian)
        #expect(routes.records.allSatisfy {
            RecordedChronologyRouteLabels(route: $0, terminal: false, language: .english).interval == nil
        })
    }

    @Test("The actual combined chronology has bounded scroll, distinct recorded times, and honest route outcomes")
    func mountedRecordedChronology() async throws {
        try requireSyntheticHost()
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: "fictional",
            projectRoot: "/synthetic/chronology", workspaceRoot: "/synthetic/chronology"))
        let file = row(path: "recorded.swift", time: "2024-01-01T00:00:03Z", message: "fictional")
        var records: [TurnRouteJournalEntry] = []
        let assignment = ModelAssignment(providerID: "fixture", modelID: "fixture")
        for index in 0..<50 {
            let startSeconds: TimeInterval = 1_704_067_200 + Double(index) + (index == 0 ? 0.125 : 0)
            let start = Date(timeIntervalSince1970: startSeconds)
            let end: Date? = index == 0 ? nil : Date(timeIntervalSince1970: 1_704_067_260)
            let error: String? = index == 0 ? "fictional untimed error" : nil
            let record = TurnRouteJournalEntry(id: UUID().uuidString, sessionID: scope.sessionID,
                role: .execution, assignment: assignment, startedAt: start, finishedAt: end,
                inputArtifacts: [], error: error)
            records.append(record)
        }
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: scope.sessionID, entries: records)
        let journal = PassiveRecordedFileJournal(scope: scope, generation: generation, rows: [file],
                                                hasEarlierRecords: false, hasOmittedPaths: false)
        let chronology = try #require(PassiveRecordedChronology(journal: journal, routes: routes))
        let emptyJournal = PassiveRecordedFileJournal(scope: scope, generation: generation, rows: [],
                                                     hasEarlierRecords: false, hasOmittedPaths: false)
        let emptyRoutes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: scope.sessionID, entries: [])
        let empty = try #require(PassiveRecordedChronology(journal: emptyJournal, routes: emptyRoutes))
        let first = try #require(routes.records.first)
        let enStart = RecordedChronologyRouteLabels(route: first, terminal: false, language: .english)
        let ruStart = RecordedChronologyRouteLabels(route: first, terminal: false, language: .russian)
        let enError = RecordedChronologyRouteLabels(route: first, terminal: true, language: .english)
        let ruError = RecordedChronologyRouteLabels(route: first, terminal: true, language: .russian)
        #expect(enStart.heading == "Recorded route start")
        #expect(enStart.time == "Recorded start (UTC): 2024-01-01T00:00:00.125Z")
        #expect(ruStart.time == "Записанное начало (UTC): 2024-01-01T00:00:00.125Z")
        #expect(enError.heading == "Route error recorded")
        #expect(enError.time == "Recorded end (UTC): Not recorded")
        #expect(enStart.interval == nil && enError.interval == "Recorded wall interval: Not recorded")
        #expect(ruError.heading == "Ошибка записана")
        #expect(ruError.time == "Записанное окончание (UTC): Не указано")
        #expect(ruError.interval == "Интервал между записанными датами: Не указано")
        let second = routes.records[1]
        let enCompleted = RecordedChronologyRouteLabels(route: second, terminal: true, language: .english)
        let ruCompleted = RecordedChronologyRouteLabels(route: second, terminal: true, language: .russian)
        #expect(enCompleted.interval == "Recorded wall interval: 59.000 s")
        #expect(ruCompleted.interval == "Интервал между записанными датами: 59.000 s")
        #expect(RecordedChronologyRouteLabels(route: second, terminal: false, language: .english).interval == nil)
        #expect(chronology.dated.count == 100 && chronology.undated.count == 1)

        let fixture = Fixture(sample: .chronology(empty))
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let emptySize = try await measure(fixture, mount: mount)
        #expect(scrollViews(in: mount.host).isEmpty)
        fixture.present(.chronology(chronology))
        let full = try await measure(fixture, mount: mount)
        let scroll = try #require(scrollViews(in: mount.host).first)
        #expect(scroll.contentView.bounds.height <= 221 && scroll.contentView.bounds.height > 20)
        #expect(full.height > emptySize.height + 30)
        fixture.present(.chronology(empty))
        let restored = try await measure(fixture, mount: mount)
        #expect(abs(restored.height - emptySize.height) <= 1)
    }

    @Test("The mounted real row has a bounded path preview and one-line message identity")
    func boundedRow() async throws {
        try requireSyntheticHost()
        let short = row(path: "src/example.swift", message: "fixture", storedUndoFlag: true)
        let fixture = Fixture(sample: .row(short))
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let initial = try await measure(fixture, mount: mount)
        fixture.present(.row(row(path: String(repeating: "nested/", count: 120) + "file.swift", message: "fixture", storedUndoFlag: true)))
        let longPath = try await measure(fixture, mount: mount)
        #expect(longPath.height > initial.height + 4)
        #expect(longPath.height < initial.height + 28, "The actual preview is limited to two path lines")
        fixture.present(.row(row(path: "src/example.swift", message: String(repeating: "synthetic-id-", count: 80), storedUndoFlag: true)))
        let longMessage = try await measure(fixture, mount: mount)
        #expect(abs(longMessage.height - initial.height) <= 1, "Message ID stays one line")
        fixture.present(.row(short))
        let restored = try await measure(fixture, mount: mount)
        #expect(abs(restored.height - initial.height) <= 1)
    }

    @Test("The mounted actual journal bounds the visible scroll area for 50 supplied records")
    func boundedJournal() async throws {
        try requireSyntheticHost()
        let fixture = Fixture(sample: .journal([], earlier: false, omitted: false))
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let emptySize = try await measure(fixture, mount: mount)
        #expect(scrollViews(in: mount.host).isEmpty)
        let records = (0..<50).map { index in
            row(id: Int64(index), path: "docs/synthetic-\(index).md", time: "2024-01-01T00:00:00Z")
        }
        fixture.present(.journal(records, earlier: true, omitted: true))
        let full = try await measure(fixture, mount: mount)
        let scroll = try #require(scrollViews(in: mount.host).first)
        #expect(scroll.contentView.bounds.height <= 221)
        #expect(scroll.contentView.bounds.height > 20)
        #expect(full.height > emptySize.height + 50 && full.height < 360)
        fixture.present(.journal([], earlier: false, omitted: false))
        let restored = try await measure(fixture, mount: mount)
        #expect(abs(restored.height - emptySize.height) <= 1)
    }

    /// - Input: simple fictional metadata. - Output: one supplied passive row.
    /// - What: no database or source material. - Dependencies: value fixture.
    private func row(id: Int64 = 1, path: String, time: String? = nil,
                     message: String? = nil, storedUndoFlag: Bool? = nil) -> PassiveRecordedFileJournal.Row {
        .init(id: id, operation: .edit, displayPath: path, recordedUTC: time, messageID: message,
              storedUndoFlag: storedUndoFlag)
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
        case row(PassiveRecordedFileJournal.Row)
        case journal([PassiveRecordedFileJournal.Row], earlier: Bool, omitted: Bool)
        case chronology(PassiveRecordedChronology)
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
                RecordedFileJournalRow(row: row, language: .english, palette: NativeRecordedFileJournalRenderingTests.palette)
            case .journal(let rows, let earlier, let omitted):
                RecordedFileJournalContent(rows: rows, hasEarlierRecords: earlier, hasOmittedPaths: omitted,
                    language: .english, palette: NativeRecordedFileJournalRenderingTests.palette)
            case .chronology(let chronology):
                RecordedChronologyContent(chronology: chronology, language: .english,
                    palette: NativeRecordedFileJournalRenderingTests.palette)
            }
        }

        var body: some View {
            let revision = fixture.revision
            VStack(alignment: .leading, spacing: 0) {
                content
                    .frame(width: NativeRecordedFileJournalRenderingTests.width, alignment: .leading)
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
        throw JournalGeometryError.unstable
    }

    private enum JournalGeometryError: Error { case unstable }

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
