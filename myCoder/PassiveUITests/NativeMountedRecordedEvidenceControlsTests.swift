import AppKit
import Foundation
import SwiftUI
import Testing
import Synchronization
import class SQLite.Connection
import MyCoderCore
import MyCoderStorage
import MyCoderServices
import MyCoderTestSupport
@testable import MyCoderUI

/// Count only the four bounded synthetic passive queries, retaining no SQL text.
private final class RecordedEvidencePanelTrace: Sendable {
    private let tables: [String]
    private let counts = Mutex([Int](repeating: 0, count: 4))

    init(tables: [String]) { self.tables = tables }

    func record(_ statement: String) {
        guard statement.contains("LIMIT 51") else { return }
        for (index, table) in tables.enumerated() where statement.contains("FROM \"\(table)\"") {
            counts.withLock { $0[index] += 1 }
        }
    }

    var value: [Int] { counts.withLock { $0 } }
}

@MainActor
private final class RecordedEvidencePanelCapture {
    @MainActor struct Press {
        let visit: UUID
        let enabled: Bool
        let configuration: PrimitiveButtonStyleConfiguration
        func trigger() { configuration.trigger() }
    }
    var controls: [PassiveRecordedEvidenceControl: Press] = [:]
    var draft: (UUID, Binding<String>)?
    var files: [PassiveRecordedFileJournal] = []
    var memories: [PassiveStoredProjectMemory] = []
    var timelines: [PassiveRecordedChronology] = []

    func fixture() -> PassiveRecordedEvidenceFixture {
        .init(language: .english,
            filePalette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray),
            memoryPalette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray),
            captureButton: { [weak self] kind, visit, configuration, enabled in
                self?.controls[kind] = .init(visit: visit, enabled: enabled, configuration: configuration)
            },
            captureDraft: { [weak self] visit, binding in self?.draft = (visit, binding) },
            presentFiles: { [weak self] value, present in
                guard let self else { return }
                Self.update(&self.files, value: value, present: present)
            },
            presentMemory: { [weak self] value, present in
                guard let self else { return }
                Self.update(&self.memories, value: value, present: present)
            },
            presentChronology: { [weak self] value, present in
                guard let self else { return }
                Self.update(&self.timelines, value: value, present: present)
            })
    }

    private static func update<T: Equatable>(_ values: inout [T], value: T, present: Bool) {
        if present {
            if !values.contains(value) { values.append(value) }
        } else {
            values.removeAll { $0 == value }
        }
    }

    var empty: Bool { files.isEmpty && memories.isEmpty && timelines.isEmpty }
}

private final class RecordedEvidencePanelWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Mount the actual production file/memory controls against a real synthetic
/// AppState and their ordinary one-use asynchronous admission paths. No
/// provider panel, persisted profile, actual Git selection or ChatPanel
/// appearance is mounted. A separate ordinary MessageStore reads the same
/// synthetic saved history, so these observations cannot imply all UI actions.
@MainActor
@Suite("Mounted passive ordinary owner evidence lifecycle", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: AppLog.scopedTestLogDestination != nil
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_RECORDED_FILE_JOURNAL"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_STORED_PROJECT_MEMORY"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeMountedRecordedEvidenceControlsTests {
    private let second: Int64 = 1_704_067_200

    private struct Owner {
        let workspace: Workspace
        let chat: ChatSession
        let source: String
        let topic: String
        let file: String
        var root: String { workspace.path }
        var journal: String { ProjectTableNamespace.tableName(projectID: root, base: "undo_stack") }
        var memory: String { ProjectTableNamespace.tableName(projectID: root, base: "memory_chunks") }
    }

    private struct RawRow: Equatable {
        let id: String
        let chat: String
        let role: String
        let body: String
        let date: Date
        let finished: Bool
        let parts: [RawPart]
    }

    private struct RawPart: Equatable {
        let id: String
        let type: String
        let body: String?
        let order: Int
    }

    @Test("Real passive controls use the current AppState owner, preserve ordinary saved history, and reject queued or retained A/B/A actions")
    func passivePanelLifecycle() async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("recorded-evidence-panel")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        try #require(db.isInMemory && db.dbPath == ":memory:" && db.startupReadReceipt != nil)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("recorded-evidence-\(UUID().uuidString)")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings {
            $0.indexRepositories = false
            $0.indexNewFolders = false
        }
        try #require(!state.serverConnected && !state.settings.indexRepositories)
        try #require(!FileManager.default.fileExists(atPath: home.path)
            && !FileManager.default.fileExists(atPath: state.registryHomeDirectory.path))
        let a = owner(home: home, label: "A"), b = owner(home: home, label: "B")
        try seed(db, sql: sql, owner: a, other: b, role: "user")
        try seed(db, sql: sql, owner: b, other: a, role: "assistant")
        state.sessions = [a.chat, b.chat]
        let routes = [route(a, role: .execution, offset: 0, error: "PRIVATE-ERROR"),
                      route(b, role: .research, offset: 2, error: nil)]
        state.modelRouteJournal = routes
        let baseline = try allRaw(db, owners: [a, b])
        try sql.execute("PRAGMA query_only = ON")
        let beforeChanges = sql.totalChanges
        let ordinary = MessageStore(bridge: bridge)
        select(a, state: state, ordinary: ordinary)
        try #require(state.contextMode == .normal && state.selectedSession?.id == a.chat.id)
        try #require(ordinary.messages.map(\.id) == [a.source, a.source + "-reply"])

        let trace = RecordedEvidencePanelTrace(tables: [a.journal, a.memory, b.journal, b.memory])
        sql.trace { trace.record($0) }
        defer { sql.trace(nil) }
        let capture = RecordedEvidencePanelCapture(), fixture = capture.fixture()
        let scene = UUID()
        let view = VStack(alignment: .leading, spacing: 8) {
            PassiveRecordedFileJournalView(fixture: fixture)
            PassiveStoredProjectMemoryView(fixture: fixture)
        }
        .environmentObject(state)
        .environment(\.passiveTextPoolOwnerID, scene)
        .environment(\.interfaceFontScale, 1)
        .defaultAppStorage(defaults)
        .frame(width: 400)
        let host = NSHostingView(rootView: view)
        let frame = NSRect(x: -20_000, y: -20_000, width: 430, height: 900)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = RecordedEvidencePanelWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try await wait(window) { ready(capture) }
        #expect(capture.empty && trace.value == [0, 0, 0, 0])
        let first = try await read(a, capture: capture, window: window, search: true)
        #expect(trace.value == [1, 1, 0, 0])
        try verify(a, display: first, role: .user, routeID: routes[0].id)

        // Use fresh actual controls, queue both reads without suspending, then
        // retire the owner A→B→A before either detached query may start.
        try await wait(window) { ready(capture) }
        let queuedJournal = try #require(capture.controls[.journal])
        let queuedMemory = try #require(capture.controls[.memory])
        let oldBackend = state.workspaceSceneBackendVisit
        queuedJournal.trigger()
        queuedMemory.trigger()
        select(b, state: state, ordinary: ordinary)
        select(a, state: state, ordinary: ordinary)
        #expect(state.workspaceSceneBackendVisit != oldBackend)
        try await wait(window) {
            capture.empty && ready(capture)
                && capture.controls[.journal]?.visit != queuedJournal.visit
                && capture.controls[.memory]?.visit != queuedMemory.visit
        }
        #expect(trace.value == [1, 1, 0, 0])
        queuedJournal.trigger()
        queuedMemory.trigger()
        #expect(trace.value == [1, 1, 0, 0])

        let staleA = try #require(capture.controls[.journal])
        let staleMemoryA = try #require(capture.controls[.memory])
        select(b, state: state, ordinary: ordinary)
        staleA.trigger()
        staleMemoryA.trigger()
        try await wait(window) {
            capture.empty && ready(capture)
                && capture.controls[.journal]?.visit != staleA.visit
                && capture.controls[.memory]?.visit != staleMemoryA.visit
        }
        #expect(trace.value == [1, 1, 0, 0])
        let other = try await read(b, capture: capture, window: window, search: false)
        try verify(b, display: other, role: .assistant, routeID: routes[1].id)
        #expect(trace.value == [1, 1, 1, 1])
        #expect(ordinary.messages.map(\.id) == [b.source, b.source + "-reply"])

        let staleB = try #require(capture.controls[.journal])
        let staleMemoryB = try #require(capture.controls[.memory])
        select(a, state: state, ordinary: ordinary)
        staleB.trigger()
        staleMemoryB.trigger()
        try await wait(window) {
            capture.empty && ready(capture)
                && capture.controls[.journal]?.visit != staleB.visit
                && capture.controls[.memory]?.visit != staleMemoryB.visit
        }
        #expect(trace.value == [1, 1, 1, 1])
        let returned = try await read(a, capture: capture, window: window, search: true)
        #expect(returned.files == first.files && returned.memory == first.memory && returned.timeline == first.timeline)
        #expect(trace.value == [2, 2, 1, 1])
        #expect(state.contextMode == .normal && state.modelRouteJournal == routes)
        #expect(ordinary.messages.map(\.id) == [a.source, a.source + "-reply"])
        #expect(!ordinary.hasUnsavedHistoryChanges && sql.totalChanges == beforeChanges)
        #expect(try allRaw(db, owners: [a, b]) == baseline)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private struct Display {
        let files: PassiveRecordedFileJournal
        let memory: PassiveStoredProjectMemory
        let timeline: PassiveRecordedChronology
    }

    private func ready(_ capture: RecordedEvidencePanelCapture) -> Bool {
        capture.controls[.journal]?.enabled == true && capture.controls[.memory]?.enabled == true && capture.draft != nil
    }

    private func read(_ owner: Owner, capture: RecordedEvidencePanelCapture, window: NSWindow,
                      search: Bool) async throws -> Display {
        if search {
            let draft = try #require(capture.draft)
            draft.1.wrappedValue = owner.topic
            try await wait(window) {
                capture.controls[.search]?.enabled == true && capture.controls[.search]?.visit != draft.0
                    && capture.controls[.search]?.visit == capture.draft?.0
            }
            let searchButton = try #require(capture.controls[.search])
            searchButton.trigger()
        } else {
            let memoryButton = try #require(capture.controls[.memory])
            memoryButton.trigger()
        }
        let beforeDisclosure = capture.controls[.chronology]?.visit
        let journalButton = try #require(capture.controls[.journal])
        journalButton.trigger()
        try await wait(window) {
            capture.files.count == 1 && capture.memories.count == 1
                && capture.controls[.chronology]?.visit != beforeDisclosure
                && capture.controls[.chronology] != nil
        }
        let chronologyButton = try #require(capture.controls[.chronology])
        chronologyButton.trigger()
        try await wait(window) { capture.timelines.count == 1 }
        let files = try #require(capture.files.first)
        let memory = try #require(capture.memories.first)
        let timeline = try #require(capture.timelines.first)
        return .init(files: files, memory: memory, timeline: timeline)
    }

    private func verify(_ owner: Owner, display: Display, role: PassiveStoredProjectMemory.SourceRole, routeID: String) throws {
        let memory = try #require(display.memory.rows.first)
        let file = try #require(display.files.rows.first)
        #expect(display.memory.scope.sessionID == owner.chat.id && display.memory.scope.projectRoot == owner.root)
        #expect(display.files.scope == display.memory.scope)
        #expect(display.memory.rows.count == 1 && display.files.rows.count == 1)
        #expect(memory.preview == owner.topic + " recorded observation" && memory.sourceMessageID == owner.source)
        #expect(memory.sourceRole == role && file.sourceRole?.rawValue == role.rawValue && file.messageID == owner.source)
        #expect(StoredProjectMemoryLabels(row: memory, language: .english).verifiedOutcome == "Verified outcome: Not recorded")
        #expect(file.displayPath == owner.file && file.sourceMessageUTC == memory.sourceMessageUTC)
        #expect(memory.sourceMessageUTC == "2024-01-01T00:00:00Z" && memory.recordedCreatedUTC == "2024-01-01T00:00:00Z")
        #expect(memory.recordedUpdatedUTC == "2024-01-01T00:00:03Z")
        #expect(display.timeline.dated.count == 3 && display.timeline.undated.isEmpty && !display.timeline.hasLimitedOrOmittedRecords)
        let fileEvents = display.timeline.dated.compactMap { event -> PassiveRecordedFileJournal.Row? in
            guard case .fileOperation(let value) = event.record else { return nil }
            return value
        }
        #expect(fileEvents == [file])
        let outcomes = display.timeline.dated.compactMap { event -> RoutingJournalTimelinePresentation.ChronologyRecord? in
            guard case .routeOutcome(let route) = event.record else { return nil }
            return route
        }
        let outcome = try #require(outcomes.first)
        #expect(outcomes.count == 1 && outcome.recordedNodeID == routeID)
        #expect(outcome.outcome == (role == .user ? .errorRecorded : .completionRecorded))
        #expect(outcome.role == (role == .user ? .execution : .research))
        #expect(!String(describing: display).contains("PRIVATE-")
                   && !String(describing: display).contains("FOREIGN-"))
    }

    private func select(_ owner: Owner, state: AppState, ordinary: MessageStore) {
        state.selectedSession = nil
        state.selectedWorkspace = owner.workspace
        state.selectedSession = owner.chat
        ordinary.loadFromDatabase(sessionId: owner.chat.id, deferNavigator: false)
    }

    private func owner(home: URL, label: String) -> Owner {
        let root = home.appendingPathComponent("project-" + label).path
        return .init(workspace: .init(id: root, name: "Synthetic " + label, path: root),
            chat: .init(id: "chat-" + label, title: "Synthetic " + label, directory: root, contextModeRaw: ContextMode.normal.rawValue),
            source: "source-" + label, topic: "topic:" + label, file: label + ".swift")
    }

    private func seed(_ db: DatabaseManager, sql: Connection, owner: Owner, other: Owner, role: String) throws {
        try db.insertProject(id: owner.root, name: owner.workspace.name, path: owner.root)
        try db.insertSession(id: owner.chat.id, projectId: owner.root, title: owner.chat.title, directory: owner.root)
        try db.insertMessage(id: owner.source, sessionId: owner.chat.id, role: role, content: "PRIVATE-SOURCE-" + owner.topic, isFinished: true)
        try db.insertMessage(id: owner.source + "-reply", sessionId: owner.chat.id, role: "assistant",
                             content: "Saved answer " + owner.topic, isFinished: true)
        try sql.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY", second, owner.source)
        try sql.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY", second + 1, owner.source + "-reply")
        try db.insertMessagePart(id: owner.source + "-part", messageId: owner.source, type: "text",
                                 content: "PRIVATE-SOURCE-" + owner.topic, sequenceOrder: 0)
        try ProjectMemoryStore.createSchema(sql, prefix: ProjectTableNamespace.tablePrefix(projectID: owner.root))
        let store = ProjectMemoryStore(db: sql, prefix: ProjectTableNamespace.tablePrefix(projectID: owner.root))
        try store.upsert(.init(id: owner.topic, projectID: owner.root, kind: "fact", text: owner.topic + " recorded observation",
            files: ["PRIVATE-FILE"], tags: ["PRIVATE-TAG"], sourceMessageID: owner.source, createdAt: second, updatedAt: second + 3))
        try store.upsert(.init(id: owner.topic + "-foreign", projectID: owner.root, kind: "fact", text: "FOREIGN-MEMORY",
            files: [], tags: [], sourceMessageID: other.source, createdAt: second, updatedAt: second + 4))
        try sql.execute("""
            CREATE TABLE "\(owner.journal)" (
                id TEXT PRIMARY KEY, session_id TEXT NOT NULL, action_type TEXT NOT NULL,
                target_path TEXT, snapshot_id TEXT, metadata TEXT, created_at INTEGER NOT NULL, can_undo INTEGER NOT NULL
            )
            """)
        let metadata = String(decoding: try JSONSerialization.data(withJSONObject: ["messageId": owner.source]), as: UTF8.self)
        try sql.run("INSERT INTO \"\(owner.journal)\" VALUES (?,?,?,?,?,?,?,?)",
                    owner.source, owner.chat.id, "edit_file", owner.root + "/" + owner.file,
                    "PRIVATE-SNAPSHOT", metadata, second + 1, Int64(1))
    }

    private func route(_ owner: Owner, role: ModelRole, offset: Int64, error: String?) -> TurnRouteJournalEntry {
        .init(id: UUID().uuidString, sessionID: owner.chat.id, role: role,
            assignment: .init(providerID: "PRIVATE-PROVIDER", modelID: "PRIVATE-MODEL"),
            startedAt: Date(timeIntervalSince1970: TimeInterval(second + offset)),
            finishedAt: Date(timeIntervalSince1970: TimeInterval(second + offset + 1)),
            inputArtifacts: ["PRIVATE-INPUT"], result: "PRIVATE-RESULT", rawResponses: ["PRIVATE-RAW"], error: error)
    }

    private func allRaw(_ db: DatabaseManager, owners: [Owner]) throws -> [RawRow] {
        try owners.flatMap { owner in
            try db.getMessageTail(sessionId: owner.chat.id, take: 20).map { row in
                let parts = try db.getMessageParts(messageId: row.id).map {
                    RawPart(id: $0.id, type: $0.type, body: $0.content, order: $0.sequenceOrder)
                }
                return RawRow(id: row.id, chat: row.sessionId, role: row.role, body: row.content,
                    date: row.createdAt, finished: row.isFinished, parts: parts)
            }
        }
    }

    private func wait(_ window: NSWindow, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(condition())
    }
}
