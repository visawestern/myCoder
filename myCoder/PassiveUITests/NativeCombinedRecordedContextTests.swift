import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderServices
@testable import MyCoderUI

/// The three existing passive projections, not a new combined storage or
/// active context. Route entries are supplied fictional persisted-format DTOs.
fileprivate struct CombinedRecordedContextSnapshot: Equatable {
    let memory: PassiveStoredProjectMemory
    let files: PassiveRecordedFileJournal
    let chronology: PassiveRecordedChronology
}

fileprivate enum CombinedRecordedPane: CaseIterable, Hashable {
    case memory, files, chronology
}

fileprivate struct CombinedRecordedPaneKey: Hashable {
    let revision: Int
    let pane: CombinedRecordedPane
}

@MainActor @Observable
fileprivate final class CombinedRecordedContextFixture {
    var snapshot: CombinedRecordedContextSnapshot
    var revision = 0
    var sizes: [CombinedRecordedPaneKey: CGSize] = [:]

    init(_ snapshot: CombinedRecordedContextSnapshot) { self.snapshot = snapshot }

    func present(_ value: CombinedRecordedContextSnapshot) {
        snapshot = value
        revision += 1
    }
}

fileprivate struct CombinedRecordedContextFixtureView: View {
    let fixture: CombinedRecordedContextFixture
    private let filePalette = RecordedFileJournalPalette(textPrimary: .white, textSecondary: .gray, textMuted: .gray)
    private let memoryPalette = StoredProjectMemoryPalette(textPrimary: .white, textSecondary: .gray, textMuted: .gray)

    var body: some View {
        let snapshot = fixture.snapshot
        let revision = fixture.revision
        HStack(alignment: .top, spacing: 12) {
            panel(.memory, revision: revision) {
                StoredProjectMemoryContent(rows: snapshot.memory.rows,
                    hasEarlierRecords: snapshot.memory.hasEarlierRecords,
                    hasOmittedInvalidSources: snapshot.memory.hasOmittedInvalidSources,
                    language: .english, palette: memoryPalette, isSearch: snapshot.memory.search != nil)
            }
            panel(.files, revision: revision) {
                RecordedFileJournalContent(rows: snapshot.files.rows, hasEarlierRecords: snapshot.files.hasEarlierRecords,
                    hasOmittedPaths: snapshot.files.hasOmittedPaths, language: .english, palette: filePalette)
            }
            panel(.chronology, revision: revision) {
                RecordedChronologyContent(chronology: snapshot.chronology, language: .english, palette: filePalette)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.interfaceFontScale, 1)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func panel<C: View>(_ pane: CombinedRecordedPane, revision: Int, @ViewBuilder content: () -> C) -> some View {
        let key = CombinedRecordedPaneKey(revision: revision, pane: pane)
        return content()
            .frame(width: 280, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                fixture.sizes[key] = size
            }
            .id(key)
    }
}

fileprivate final class CombinedRecordedContextWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Combined passive recorded-control fixture", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_RECORDED_FILE_JOURNAL"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_STORED_PROJECT_MEMORY"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeCombinedRecordedContextTests {
    private let rootA = "/synthetic-combined-project-é"
    private let rootB = "/synthetic-combined-project-e\u{301}"
    private let chatA = "combined-chat-é"
    private let chatB = "combined-chat-e\u{301}"
    private let sourceA = "combined-source-é"
    private let sourceB = "combined-source-e\u{301}"
    private let time: Int64 = 1_704_067_200

    @Test("Three actual passive views preserve the exact A/B/A control records and honest unknowns")
    func combinedControl() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        try #require(rootA == rootB && !rootA.utf8.elementsEqual(rootB.utf8))
        try #require(chatA == chatB && !chatA.utf8.elementsEqual(chatB.utf8))
        try #require(sourceA == sourceB && !sourceA.utf8.elementsEqual(sourceB.utf8))
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        try seed(db)
        let scopeA = try #require(PassiveRecordedFileJournalScope(sessionID: chatA, projectRoot: rootA, workspaceRoot: rootA))
        let scopeB = try #require(PassiveRecordedFileJournalScope(sessionID: chatB, projectRoot: rootB, workspaceRoot: rootB))
        let queryA = try #require(PassiveStoredMemorySearchQuery(literal: "topic:A"))
        let queryB = try #require(PassiveStoredMemorySearchQuery(literal: "topic:B"))
        let supplied = [route(chatA, role: .execution, start: time, end: time + 2, error: "PRIVATE-ERROR"),
                        route(chatB, role: .research, start: time + 1, error: "PRIVATE-B"),
                        route(chatA, role: .review, start: time + 3, end: time + 4),
                        route(chatA, role: .planning, start: time + 5)]
        let entries = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: JSONEncoder().encode(supplied))
        let first = try read(db, scope: scopeA, generation: generation, query: queryA, entries: entries)
        try verifyA(first, errorNode: entries[0].id)
        let fixture = CombinedRecordedContextFixture(first)
        let window = mount(CombinedRecordedContextFixtureView(fixture: fixture))
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let initialSize = try await measure(fixture, window: window)

        let second = try read(db, scope: scopeB, generation: generation, query: queryB, entries: entries)
        try verifyB(second, errorNode: entries[1].id)
        let foreignRoutes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: chatB, entries: entries)
        #expect(PassiveRecordedChronology(journal: first.files, routes: foreignRoutes) == nil)
        fixture.present(second)
        let secondSize = try await measure(fixture, window: window)
        #expect(first.memory.scope != second.memory.scope && first.files.scope != second.files.scope)
        #expect(CombinedRecordedPane.allCases.contains { pane in
            abs((initialSize[pane]?.height ?? 0) - (secondSize[pane]?.height ?? 0)) > 5
        })

        let reopened = try read(db, scope: scopeA, generation: generation, query: queryA, entries: entries)
        #expect(reopened == first)
        try verifyA(reopened, errorNode: entries[0].id)
        fixture.present(reopened)
        let restoredSize = try await measure(fixture, window: window)
        #expect(sameSize(initialSize, restoredSize))
    }

    private func verifyA(_ snapshot: CombinedRecordedContextSnapshot, errorNode: String) throws {
        #expect(snapshot.memory.rows.map(\.preview) == ["topic:A unknown detail", "topic:A saved build decision"])
        #expect(snapshot.memory.rows.map(\.recordedKind) == [nil, .decision])
        let known = try #require(snapshot.memory.rows.last)
        let knownLabels = StoredProjectMemoryLabels(row: known, language: .english)
        #expect(known.sourceMessageID.utf8.elementsEqual(sourceA.utf8))
        #expect(knownLabels.sourceRole == "Existing stored source message role: User message")
        #expect(knownLabels.sourceTime.hasSuffix("2024-01-01T00:00:01Z"))
        #expect(knownLabels.verifiedOutcome == "Verified outcome: Not recorded")
        let extra = try #require(snapshot.memory.rows.first)
        #expect(extra.sourceMessageUTC == nil && extra.recordedKind == nil)
        #expect(StoredProjectMemoryLabels(row: extra, language: .english).verifiedOutcome == "Verified outcome: Not recorded")
        #expect(Set(snapshot.files.rows.map(\.displayPath)) == Set(["build.swift", "undated-note.txt"]))
        #expect(snapshot.files.hasOmittedPaths)
        let file = try #require(snapshot.files.rows.first { $0.displayPath == "build.swift" })
        let fileLabels = RecordedFileJournalRowLabels(row: file, language: .english)
        #expect(fileLabels.operation == "Recorded file edit")
        #expect(fileLabels.sourceRole == knownLabels.sourceRole && fileLabels.sourceTime == knownLabels.sourceTime)
        #expect(file.messageID?.utf8.elementsEqual(known.sourceMessageID.utf8) == true)
        #expect(fileLabels.message == "Recorded same-chat message ID: " + known.sourceMessageID)
        #expect(fileLabels.time == "Recorded operation time (UTC): 2024-01-01T00:00:03Z")
        let unknown = try #require(snapshot.files.rows.first { $0.displayPath == "undated-note.txt" })
        #expect(unknown.recordedUTC == nil && unknown.messageID == nil)
        #expect(snapshot.chronology.dated.map(\.utc) == [
            "2024-01-01T00:00:00Z", "2024-01-01T00:00:02Z", "2024-01-01T00:00:03Z",
            "2024-01-01T00:00:03Z", "2024-01-01T00:00:04Z", "2024-01-01T00:00:05Z"])
        #expect(snapshot.chronology.undated.count == 1 && snapshot.chronology.hasLimitedOrOmittedRecords)
        try #require(snapshot.chronology.dated.count == 6)
        guard case .fileOperation(let chronologicalFile) = snapshot.chronology.dated[3].record else {
            Issue.record("Missing exact A file row at the tied recorded time")
            return
        }
        #expect(chronologicalFile == file)
        #expect(chronologicalFile.messageID?.utf8.elementsEqual(known.sourceMessageID.utf8) == true)
        guard case .routeOutcome(let failed) = snapshot.chronology.dated[1].record else {
            Issue.record("Missing recorded A error")
            return
        }
        let routeLabels = RecordedChronologyRouteLabels(route: failed, terminal: true, language: .english)
        #expect(routeLabels.heading == "Route error recorded" && routeLabels.interval == "Recorded wall interval: 2.000 s")
        #expect(failed.recordedNodeID?.utf8.elementsEqual(errorNode.utf8) == true)
        #expect(routeLabels.node == "Recorded route node ID: " + errorNode)
        #expect(!String(describing: snapshot).contains("PRIVATE-"))
        #expect(!String(describing: snapshot).contains("FOREIGN-"))
    }

    private func verifyB(_ snapshot: CombinedRecordedContextSnapshot, errorNode: String) throws {
        #expect(snapshot.memory.rows.map(\.preview) == ["topic:B saved design note"])
        let memory = try #require(snapshot.memory.rows.first)
        let memoryLabels = StoredProjectMemoryLabels(row: memory, language: .english)
        #expect(memory.sourceMessageID.utf8.elementsEqual(sourceB.utf8))
        #expect(memoryLabels.sourceRole == "Existing stored source message role: Assistant message")
        #expect(memoryLabels.sourceTime == "Existing stored source message time (UTC): Not recorded")
        #expect(memoryLabels.verifiedOutcome == "Verified outcome: Not recorded")
        #expect(snapshot.files.rows.map(\.displayPath) == ["design.swift"] && !snapshot.files.hasOmittedPaths)
        let file = try #require(snapshot.files.rows.first)
        let fileLabels = RecordedFileJournalRowLabels(row: file, language: .english)
        #expect(fileLabels.operation == "Recorded file write" && fileLabels.sourceTime == memoryLabels.sourceTime)
        #expect(fileLabels.sourceRole == memoryLabels.sourceRole)
        #expect(file.messageID?.utf8.elementsEqual(memory.sourceMessageID.utf8) == true)
        #expect(fileLabels.message == "Recorded same-chat message ID: " + memory.sourceMessageID)
        #expect(snapshot.chronology.dated.map(\.utc) == ["2024-01-01T00:00:01Z", "2024-01-01T00:00:04Z"])
        #expect(snapshot.chronology.undated.count == 1 && !snapshot.chronology.hasLimitedOrOmittedRecords)
        try #require(snapshot.chronology.undated.count == 1 && snapshot.chronology.dated.count == 2)
        guard case .fileOperation(let chronologicalFile) = snapshot.chronology.dated[1].record else {
            Issue.record("Missing exact B file row at its recorded time")
            return
        }
        #expect(chronologicalFile == file)
        #expect(chronologicalFile.messageID?.utf8.elementsEqual(memory.sourceMessageID.utf8) == true)
        guard case .routeOutcome(let error) = snapshot.chronology.undated[0].record else {
            Issue.record("Missing undated B error")
            return
        }
        let routeLabels = RecordedChronologyRouteLabels(route: error, terminal: true, language: .english)
        #expect(routeLabels.heading == "Route error recorded" && routeLabels.interval == "Recorded wall interval: Not recorded")
        #expect(error.recordedNodeID?.utf8.elementsEqual(errorNode.utf8) == true)
        #expect(routeLabels.node == "Recorded route node ID: " + errorNode)
        #expect(!String(describing: snapshot).contains("PRIVATE-") && !String(describing: snapshot).contains("FOREIGN-"))
    }

    private func read(_ db: DatabaseManager, scope: PassiveRecordedFileJournalScope,
                      generation: DatabaseStartupReadReceipt, query: PassiveStoredMemorySearchQuery,
                      entries: [TurnRouteJournalEntry]) throws -> CombinedRecordedContextSnapshot {
        let storedMemory = try db.readPassiveStoredProjectMemory(scope: scope, expectedGeneration: generation, search: query)
        let storedFiles = try db.readPassiveRecordedFileJournal(scope: scope, expectedGeneration: generation)
        let memory = try #require(storedMemory)
        let files = try #require(storedFiles)
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: scope.sessionID, entries: entries)
        let chronology = try #require(PassiveRecordedChronology(journal: files, routes: routes))
        #expect(memory.scope == scope && files.scope == scope && memory.generation == generation && files.generation == generation)
        return .init(memory: memory, files: files, chronology: chronology)
    }

    private func seed(_ db: DatabaseManager) throws {
        let connection = try #require(db.db)
        for (root, chat) in [(rootA, chatA), (rootB, chatB)] {
            try db.insertProject(id: root, name: "Synthetic recorded project", path: root)
            try db.insertSession(id: chat, projectId: root, title: "Synthetic recorded chat", directory: root)
            try ProjectMemoryStore.createSchema(connection, prefix: ProjectTableNamespace.tablePrefix(projectID: root))
            let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
            try connection.execute("""
                CREATE TABLE "\(table)" (
                  id TEXT PRIMARY KEY, session_id TEXT NOT NULL, action_type TEXT NOT NULL,
                  target_path TEXT, snapshot_id TEXT, metadata TEXT, created_at INTEGER NOT NULL, can_undo INTEGER NOT NULL)
                """)
        }
        try db.insertMessage(id: sourceA, sessionId: chatA, role: "user", content: "PRIVATE-SOURCE-A")
        try db.insertMessage(id: sourceB, sessionId: chatB, role: "assistant", content: "PRIVATE-SOURCE-B")
        try db.insertMessage(id: "unknown-A", sessionId: chatA, role: "assistant", content: "PRIVATE-SOURCE-UNKNOWN")
        try connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY", time + 1, sourceA)
        for source in [sourceB, "unknown-A"] {
            try connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY", Int64(253_402_300_800), source)
        }
        let memoryA = ProjectMemoryStore(db: connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        let memoryB = ProjectMemoryStore(db: connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootB))
        func remember(_ store: ProjectMemoryStore, root: String, id: String, kind: String,
                      text: String, source: String, updated: Int64) throws {
            try store.upsert(.init(id: id, projectID: root, kind: kind, text: text, files: ["PRIVATE-FILE"],
                tags: ["PRIVATE-TAG"], sourceMessageID: source, createdAt: time, updatedAt: updated))
        }
        try remember(memoryA, root: rootA, id: "a-build", kind: "decision", text: "topic:A saved build decision",
                     source: sourceA, updated: time + 10)
        try remember(memoryA, root: rootA, id: "a-unknown", kind: "unknown-kind", text: "topic:A unknown detail",
                     source: "unknown-A", updated: time + 11)
        try remember(memoryB, root: rootB, id: "b-design", kind: "fact", text: "topic:B saved design note",
                     source: sourceB, updated: time + 12)
        try remember(memoryA, root: rootA, id: "foreign", kind: "fact", text: "topic:A FOREIGN-MEMORY",
                     source: sourceB, updated: time + 13)
        func record(root: String, chat: String, action: String, path: String, date: Int64,
                    source: String? = nil) throws {
            let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
            let meta = try source.map { id in
                String(decoding: try JSONSerialization.data(withJSONObject: ["messageId": id]), as: UTF8.self)
            }
            try connection.run("INSERT INTO \"\(table)\" VALUES (?,?,?,?,?,?,?,?)",
                UUID().uuidString, chat, action, path, "PRIVATE-SNAPSHOT", meta, date, Int64(1))
        }
        try record(root: rootA, chat: chatA, action: "edit_file", path: rootA + "/build.swift",
                   date: time + 3, source: sourceA)
        try record(root: rootA, chat: chatA, action: "append_file", path: rootA + "/undated-note.txt",
                   date: 253_402_300_800)
        try record(root: rootB, chat: chatB, action: "write_file", path: rootB + "/design.swift",
                   date: time + 4, source: sourceB)
        try record(root: rootA, chat: chatB, action: "edit_file", path: rootA + "/FOREIGN-FILE",
                   date: time + 6, source: sourceB)
        try record(root: rootA, chat: chatA, action: "edit_file", path: "/outside/FOREIGN-FILE",
                   date: time + 7, source: sourceA)
    }

    private func route(_ chat: String, role: ModelRole, start: Int64, end: Int64? = nil,
                       error: String? = nil) -> TurnRouteJournalEntry {
        .init(id: UUID().uuidString, sessionID: chat, role: role,
            assignment: ModelAssignment(providerID: "PRIVATE-PROVIDER", modelID: "PRIVATE-MODEL"),
            startedAt: Date(timeIntervalSince1970: TimeInterval(start)),
            finishedAt: end.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            inputArtifacts: ["PRIVATE-ARTIFACT"], result: "PRIVATE-RESULT", rawResponses: ["PRIVATE-RAW"], error: error)
    }

    private func mount<V: View>(_ content: V) -> NSWindow {
        let frame = NSRect(x: -20_000, y: -20_000, width: 920, height: 760)
        let window = CombinedRecordedContextWindow(contentRect: frame, styleMask: [.borderless],
                                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func measure(_ fixture: CombinedRecordedContextFixture, window: NSWindow) async throws
        -> [CombinedRecordedPane: CGSize] {
        let deadline = ContinuousClock.now + .seconds(4)
        let revision = fixture.revision
        var previous: [CombinedRecordedPane: CGSize] = [:]
        var stable = 0
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let current = Dictionary(uniqueKeysWithValues: CombinedRecordedPane.allCases.compactMap { pane in
                fixture.sizes[.init(revision: revision, pane: pane)].map { (pane, $0) }
            })
            if current.count == 3 && current.values.allSatisfy({ abs($0.width - 280) <= 1 && $0.height > 4 && $0.height.isFinite }) {
                stable = sameSize(previous, current) ? stable + 1 : 1
                previous = current
                if stable >= 3 { return current }
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        throw CancellationError()
    }

    private func sameSize(_ lhs: [CombinedRecordedPane: CGSize], _ rhs: [CombinedRecordedPane: CGSize]) -> Bool {
        CombinedRecordedPane.allCases.allSatisfy { pane in
            guard let a = lhs[pane], let b = rhs[pane] else { return false }
            return abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
        }
    }
}
