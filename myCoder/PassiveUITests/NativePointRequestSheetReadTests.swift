import AppKit
import Foundation
import Observation
import SwiftUI
import Synchronization
import class SQLite.Connection
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class PointSheetCapture {
    struct Presented {
        let owner: PointInspectorOwner
        let page: PointCopy
        let details: PointTaskDetails
        let selection: Binding<PointCopy>
        let size: CGSize
    }
    var presented: Presented?
    var unavailable: PointInspectorOwner?

    func fixture() -> PointRequestSheetFixture {
        .init(language: .english,
            palette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray),
            background: .white,
            present: { [weak self] owner, page, details, selection, size in
                self?.presented = .init(owner: owner, page: page, details: details, selection: selection, size: size)
            }, unavailable: { [weak self] owner in self?.unavailable = owner })
    }
}

@MainActor @Observable
private final class PointSheetScene {
    var id: UUID
    init(_ id: UUID) { self.id = id }
}

@MainActor
private struct PointSheetSceneMount: View {
    let sheet: PointRequestSheet
    let scene: PointSheetScene

    var body: some View { sheet.environment(\.passiveTextPoolOwnerID, scene.id) }
}

private enum PointSheetFixtureError: Error { case wouldIntersectDisplay }

private final class PointSheetOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Only synthetic SQLite SELECT counts. No SQL or user data is retained.
private final class PointSheetReadTrace: Sendable {
    private let count = Mutex(0)

    func record(_ statement: String) {
        if statement.contains("point_task_log") && statement.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("SELECT") {
            count.withLock { $0 += 1 }
        }
    }

    var value: Int { count.withLock { $0 } }
}

/// Real passive sheet, mounted in a nonkey offscreen host only. It never opens
/// a native sheet, invokes note actions, compares Git, or dispatches requests.
@MainActor
@Suite("Offscreen request detail read and presentation", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_POINT_REQUEST_SHEET"] == "1"
                    && AppLog.scopedTestLogDestination != nil))
struct NativePointRequestSheetReadTests {
    private let date = Date(timeIntervalSince1970: 1_704_067_200)

    private struct Request {
        let workspace: Workspace
        let chat: ChatSession
        let snapshot: PointRequestSnapshot
        let user: Message
        let preparations: RecordedLocalPreparationAttempts?
        var label: String { chat.title }
    }

    private struct Raw: Equatable {
        let id: String
        let role: String
        let text: String
        let metadata: String?
        let parts: [String]
    }

    @Test("Mounted request pages retain exact records A/B/A in the same and different projects, rejecting stale owners",
          arguments: [false, true])
    func mountedRead(sharedProject: Bool) async throws {
        try #require(TestRunDetector.isRunningTests && AppLog.scopedTestLogDestination != nil)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("point-sheet-read")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("point-sheet-\(UUID().uuidString)")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let env = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                 workspaceServices: WorkspaceSharedServices())
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: env)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings {
            $0.indexRepositories = false
            $0.indexNewFolders = false
        }
        try #require(!state.serverConnected && !state.settings.indexRepositories)
        try #require(!FileManager.default.fileExists(atPath: home.path)
            && !FileManager.default.fileExists(atPath: state.registryHomeDirectory.path))
        let a = try seed(db, bridge: bridge, home: home, generation: generation, label: "A", completed: true)
        var foreignSources: [PointTaskEvent] = []
        if sharedProject {
            let original = try #require(try db.pointEvents(scope: scope(a), generation: generation))
            foreignSources = [try #require(original.first { $0.kind == .observed })]
        }
        let b = try seed(db, bridge: bridge, home: home, generation: generation, label: "B",
                         completed: sharedProject, existingWorkspace: sharedProject ? a.workspace : nil,
                         capturedSources: foreignSources)
        #expect((a.workspace.path == b.workspace.path) == sharedProject)
        #expect(a.chat.id != b.chat.id)
        if sharedProject {
            try #require(b.preparations != nil && b.preparations != a.preparations)
            try #require(b.snapshot.sources == foreignSources && foreignSources.count == 1)
        } else {
            #expect(b.preparations == nil)
        }
        state.sessions = [a.chat, b.chat]
        let ordinary = MessageStore(bridge: bridge)
        let baseline = try raw(db, requests: [a, b])
        let eventsA = try #require(try db.pointEvents(scope: scope(a), generation: generation))
        let eventsB = try #require(try db.pointEvents(scope: scope(b), generation: generation))
        try sql.execute("PRAGMA query_only = ON")
        let beforeChanges = sql.totalChanges
        let trace = PointSheetReadTrace()
        sql.trace { trace.record($0) }
        defer { sql.trace(nil) }

        let scene = UUID(), otherScene = UUID()
        select(a, state: state, ordinary: ordinary)
        try #require(state.contextMode == .normal && ordinary.messages.map(\.id) == [a.snapshot.userID, a.snapshot.assistantID])
        let oldA = try owner(a, state: state, scene: scene)
        let firstTrace = trace.value
        try await read(a, owner: oldA, scene: scene, expectedEvents: eventsA, state: state, defaults: defaults)
        #expect(trace.value > firstTrace)
        try await sceneRoundTrip(a, owner: oldA, scene: scene, otherScene: otherScene,
                                 state: state, defaults: defaults, trace: trace)

        // The process-wide workspace is unchanged; scene alone must invalidate the old owner.
        #expect(!oldA.isCurrent(state, scene: otherScene))
        let beforeForeign = trace.value
        try await unavailable(a, owner: oldA, scene: otherScene, state: state, defaults: defaults)
        #expect(trace.value == beforeForeign)

        select(b, state: state, ordinary: ordinary)
        let ownerB = try owner(b, state: state, scene: scene)
        try await read(b, owner: ownerB, scene: scene, expectedEvents: eventsB, state: state, defaults: defaults)
        let expectedB = sharedProject ? [b.snapshot.userID, b.snapshot.assistantID] : [b.snapshot.userID]
        #expect(ordinary.messages.map(\.id) == expectedB)
        select(a, state: state, ordinary: ordinary)
        #expect(!oldA.isCurrent(state, scene: scene))
        let beforeRetired = trace.value
        try await unavailable(a, owner: oldA, scene: scene, state: state, defaults: defaults)
        #expect(trace.value == beforeRetired)
        let freshA = try owner(a, state: state, scene: scene)
        #expect(freshA != oldA)
        try await read(a, owner: freshA, scene: scene, expectedEvents: eventsA, state: state, defaults: defaults)

        // A local row can have a plausible scope, yet lack persisted request proof.
        // The actual sheet must show unavailable, not its unsupported request overview.
        let missingSnapshot = PointRequestSnapshot(requestID: "missing-A", userID: a.user.id,
            assistantID: "reserved-missing-A", mode: .pointContext, recordedAt: date,
            sessionID: a.chat.id, projectRoot: a.workspace.path, prompt: a.user.content,
            materials: [], sources: [], omitted: 0)
        var missingUser = a.user
        missingUser.sendInfo?.pointRequest = missingSnapshot
        let missing = Request(workspace: a.workspace, chat: a.chat, snapshot: missingSnapshot,
                              user: missingUser, preparations: nil)
        let missingOwner = try owner(missing, state: state, scene: scene)
        let beforeAbsent = trace.value
        try await unavailable(missing, owner: missingOwner, scene: scene, state: state, defaults: defaults)
        #expect(trace.value > beforeAbsent)

        #expect(state.contextMode == .normal && !ordinary.hasUnsavedHistoryChanges)
        #expect(ordinary.messages.map(\.id) == [a.snapshot.userID, a.snapshot.assistantID])
        #expect(sql.totalChanges == beforeChanges)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(try raw(db, requests: [a, b]) == baseline)
        #expect(try db.pointEvents(scope: scope(a), generation: generation) == eventsA)
        #expect(try db.pointEvents(scope: scope(b), generation: generation) == eventsB)
    }

    private func seed(_ db: DatabaseManager, bridge: DatabaseBridge, home: URL,
                      generation: DatabaseStartupReadReceipt, label: String, completed: Bool,
                      existingWorkspace: Workspace? = nil, capturedSources: [PointTaskEvent] = []) throws -> Request {
        let root = existingWorkspace?.path ?? home.appendingPathComponent("project-" + label).path
        let workspace = existingWorkspace ?? Workspace(id: root, name: label, path: root)
        let chat = ChatSession(id: "chat-" + label, title: label, directory: root,
                               contextModeRaw: ContextMode.normal.rawValue)
        if existingWorkspace == nil {
            try db.insertProject(id: root, name: label, path: root)
        }
        try db.insertSession(id: chat.id, projectId: root, title: label, directory: root)
        // The same-project neighbour retains a deliberately fictional forbidden
        // line in the transcript; the passive request excerpts must not show it.
        let prompt = "Synthetic request " + label
            + (existingWorkspace == nil ? "" : "\npassword=fixture-only-hidden-neighbour")
        let capture = PointRequestSnapshot(requestID: "request-" + label, userID: "user-" + label,
            assistantID: "assistant-" + label, mode: completed ? .pointContext : .orchestrator,
            recordedAt: date, sessionID: chat.id, projectRoot: root, prompt: prompt,
            materials: [
                .init(key: label + "-first", label: label + "-first.swift", fingerprint: "same-1", status: .unchanged),
                .init(key: label + "-second", label: label + "-second.swift", fingerprint: "same-2", status: .unchanged),
                .init(key: label + "-new", label: label + "-new.swift", fingerprint: "new", status: .added),
                .init(key: label + "-changed", label: label + "-changed.swift", fingerprint: "updated", status: .changed),
                .init(key: label + "-missing", label: label + "-missing.swift", fingerprint: "older", status: .missing)
            ], sources: capturedSources, omitted: 0)
        var sendInfo = MessageSendInfo(modelID: "synthetic-model", providerID: "synthetic-provider", sentAt: date)
        sendInfo.pointRequest = capture
        let user = Message(id: capture.userID, role: .user, content: prompt,
                           isFinished: true, sendInfo: sendInfo, timestamp: date)
        try #require(bridge.saveMessageReportingFailure(user, sessionId: chat.id))
        var preparations: RecordedLocalPreparationAttempts? = nil
        if completed {
            let first = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: date))
            let error = RecordedAPIAttempt(ordinal: 1, kind: .stream, startedAt: date.addingTimeInterval(1),
                finishedAt: date.addingTimeInterval(2), outcome: .failed, reports: [])
            let report = try #require(RecordedAPIAttempt.Report(event: #"{"usage":{"prompt_tokens":6,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#,
                                                               eventNumber: 1))
            let next = RecordedAPIAttempt(ordinal: 2, kind: .completion, startedAt: date.addingTimeInterval(3),
                finishedAt: date.addingTimeInterval(4), outcome: .response, reports: [report])
            let saved = try #require(RecordedLocalPreparationAttempts([first.recording([error, next])]))
            preparations = saved
            let reply = Message(id: capture.assistantID, role: .assistant, content: "Synthetic model statement " + label,
                isFinished: true, recordedLocalPreparationAttempts: saved, timestamp: date.addingTimeInterval(5))
            try #require(bridge.saveMessageReportingFailure(reply, sessionId: chat.id))
            try seedJournal(db, root: root, chat: chat.id, assistant: capture.assistantID, label: label)
        }
        let request = Request(workspace: workspace, chat: chat, snapshot: capture, user: user, preparations: preparations)
        let bound = try scope(request)
        let requirement = try db.addPointNote(scope: bound, generation: generation, requestID: capture.requestID,
                                             kind: .requirement, detail: label + " readable labels")
        _ = try db.addPointNote(scope: bound, generation: generation, requestID: capture.requestID,
                                kind: .requirement, detail: label + " independent result")
        _ = try db.addPointNote(scope: bound, generation: generation, requestID: capture.requestID,
                                kind: .wait, detail: label + " waiting for check")
        if completed {
            _ = try db.addPointNote(scope: bound, generation: generation, requestID: capture.requestID,
                                   kind: .failed, detail: label + " prior clipped label", reference: requirement.id)
            _ = try db.addPointNote(scope: bound, generation: generation, requestID: capture.requestID,
                                   kind: .observed, detail: label + " observed readable label", reference: requirement.id)
        }
        return request
    }

    /// - Input: a synthetic saved assistant row and project.
    /// - Output: two persisted file journal records with valid typed metadata.
    /// - What: create storage fixtures only; no file or Git operation is performed.
    /// - Dependencies: in-memory SQLite and the exact historical metadata contract.
    private func seedJournal(_ db: DatabaseManager, root: String, chat: String, assistant: String, label: String) throws {
        let sql = try #require(db.db)
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE IF NOT EXISTS "\(table)" (session_id TEXT, action_type TEXT, target_path TEXT,
                                      created_at INTEGER, metadata TEXT, can_undo INTEGER)
            """)
        let before = String(repeating: "1", count: 40), after = String(repeating: "2", count: 40)
        let payload = try JSONSerialization.data(withJSONObject: ["messageId": assistant,
                                                                 "beforeBlob": before, "afterBlob": after])
        let metadata = String(decoding: payload, as: UTF8.self)
        for (path, time) in [(label + "-edit.swift", Int64(1_704_067_206)),
                             (label + "-undated.md", Int64(253_402_300_800))] {
            try sql.run("INSERT INTO \"\(table)\" VALUES (?,'edit_file',?,?,?,1)",
                        chat, root + "/" + path, time, metadata)
        }
    }

    private func scope(_ request: Request) throws -> PassiveRecordedFileJournalScope {
        try #require(PassiveRecordedFileJournalScope(sessionID: request.chat.id,
            projectRoot: request.workspace.path, workspaceRoot: request.workspace.path))
    }

    private func select(_ request: Request, state: AppState, ordinary: MessageStore) {
        state.selectedSession = nil
        state.selectedWorkspace = request.workspace
        state.selectedSession = request.chat
        ordinary.loadFromDatabase(sessionId: request.chat.id, deferNavigator: false)
    }

    private func owner(_ request: Request, state: AppState, scene: UUID) throws -> PointInspectorOwner {
        try #require(PointInspectorOwner(app: state, scene: scene, session: request.chat.id,
                                         snapshot: request.snapshot, message: request.user))
    }

    private func raw(_ db: DatabaseManager, requests: [Request]) throws -> [Raw] {
        try requests.flatMap { request in
            try db.getMessageTail(sessionId: request.chat.id, take: 20).map { row in
                let parts = try db.getMessageParts(messageId: row.id).map(\.id)
                return Raw(id: row.id, role: row.role, text: row.content, metadata: row.metadata, parts: parts)
            }
        }
    }

    private func read(_ request: Request, owner: PointInspectorOwner, scene: UUID,
                      expectedEvents: [PointTaskEvent], state: AppState, defaults: TestDefaults) async throws {
        let capture = PointSheetCapture()
        let savedSettings = state.settings
        let savedAccess = state.accessLevel
        let savedMode = state.contextMode
        let window = try mount(request, owner: owner, scene: scene, state: state, defaults: defaults, capture: capture)
        defer { close(window) }
        for page in [PointCopy.input, .notes, .timeline, .verification] {
            if page != .input {
                let mounted = try #require(capture.presented)
                mounted.selection.wrappedValue = page
            }
            try await wait(window) { capture.presented?.page == page && (capture.presented?.size.height ?? 0) > 0 }
            let receipt = try #require(capture.presented)
            #expect(receipt.owner == owner && receipt.size.width > 0 && capture.unavailable == nil)
            #expect(receipt.details.events == expectedEvents && receipt.details.preparations == request.preparations)
            #expect(receipt.details.events.allSatisfy { $0.requestID == request.snapshot.requestID })
            #expect(receipt.details.verifiedSources.isEmpty)
            #expect(!receipt.details.events.contains { $0.detail.contains("fixture-only-hidden-neighbour") })
            #expect(!PointTaskEvent.excerpt(request.user.content).contains("fixture-only-hidden-neighbour"))
            #expect(state.settings == savedSettings && state.accessLevel == savedAccess && state.contextMode == savedMode)
            let materials = receipt.owner.snapshot.materials
            #expect(materials == request.snapshot.materials)
            #expect(materials.map(\.key) == ["first", "second", "new", "changed", "missing"].map { request.label + "-" + $0 })
            #expect(materials.map(\.status) == [.unchanged, .unchanged, .added, .changed, .missing])
            let review = PointTaskReview.rows(receipt.details.events)
            #expect(review.count == 2)
            #expect(review.map(\.evidence?.kind) == (request.preparations == nil ? [nil, nil] : [.observed, nil]))
            let timeline = PointTimeline.project(receipt.details)
            #expect(timeline.dated.contains { $0.event?.kind == .wait })
            #expect(timeline.dated.contains { $0.event?.kind == .statement } == (request.preparations != nil))
            #expect(timeline.dated.compactMap(\.attempt?.outcome) == (request.preparations == nil ? [] : [.failed, .response]))
            if request.preparations != nil {
                let files = try #require(receipt.details.files)
                #expect(files.scope == owner.scope.files && files.generation == owner.generation)
                #expect(files.rows.map(\.displayPath) == [request.label + "-undated.md", request.label + "-edit.swift"])
                #expect(files.rows.allSatisfy { $0.messageID == request.snapshot.assistantID
                    && $0.sourceRole == .assistant && $0.operation == .edit && $0.change != nil })
                #expect(!files.hasEarlierRecords && !files.hasOmittedPaths)
                let dated = try #require(timeline.dated.first { $0.file != nil }?.file)
                #expect(dated.displayPath == request.label + "-edit.swift")
                #expect(dated.recordedUTC == "2024-01-01T00:00:06Z" && dated.fileCategory == .source)
                #expect(timeline.undatedFiles.count == 1)
                let undated = try #require(timeline.undatedFiles.first)
                #expect(undated.displayPath == request.label + "-undated.md")
                #expect(undated.recordedUTC == nil && undated.fileCategory == .documentation)
            } else {
                #expect(receipt.details.files == nil && timeline.undatedFiles.isEmpty)
                #expect(timeline.dated.allSatisfy { $0.file == nil })
            }
        }
    }

    /// - Input: the same mounted owner while only its SwiftUI scene changes.
    /// - Output: unavailable for the foreign scene, then a genuinely fresh read on return.
    /// - What: a previously delivered receipt cannot revive on scene A→B→A.
    /// - Dependencies: actual dynamic environment and bounded read trace.
    private func sceneRoundTrip(_ request: Request, owner: PointInspectorOwner, scene: UUID, otherScene: UUID,
                                state: AppState, defaults: TestDefaults, trace: PointSheetReadTrace) async throws {
        let capture = PointSheetCapture(), dynamicScene = PointSheetScene(scene)
        let window = try mount(request, owner: owner, scene: scene, state: state, defaults: defaults,
                               capture: capture, dynamicScene: dynamicScene)
        defer { close(window) }
        try await wait(window) { capture.presented?.owner == owner && (capture.presented?.size.height ?? 0) > 0 }
        let before = trace.value
        capture.presented = nil
        dynamicScene.id = otherScene
        try await wait(window) { capture.unavailable == owner }
        #expect(capture.presented == nil && trace.value == before)
        capture.unavailable = nil
        dynamicScene.id = scene
        try await wait(window) { capture.presented?.owner == owner && (capture.presented?.size.height ?? 0) > 0 }
        #expect(trace.value > before && capture.unavailable == nil)
    }

    private func unavailable(_ request: Request, owner: PointInspectorOwner, scene: UUID,
                             state: AppState, defaults: TestDefaults) async throws {
        let capture = PointSheetCapture()
        let window = try mount(request, owner: owner, scene: scene, state: state, defaults: defaults, capture: capture)
        defer { close(window) }
        try await wait(window) { capture.unavailable == owner }
        #expect(capture.presented == nil)
    }

    private func mount(_ request: Request, owner: PointInspectorOwner, scene: UUID, state: AppState,
                       defaults: TestDefaults, capture: PointSheetCapture, dynamicScene: PointSheetScene? = nil) throws -> NSWindow {
        let sheet = PointRequestSheet(snapshot: request.snapshot, message: request.user, owner: owner,
                                      fixture: capture.fixture())
        let content = PointSheetSceneMount(sheet: sheet, scene: dynamicScene ?? PointSheetScene(scene))
            .environmentObject(state)
            .environment(\.interfaceFontScale, 1)
            .defaultAppStorage(defaults)
            .preferredColorScheme(.light)
            .frame(width: 720, height: 560)
        let host = NSHostingView(rootView: content)
        let x = (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 20_000
        let y = (NSScreen.screens.map(\.frame.minY).min() ?? 0) - 20_000
        let frame = NSRect(x: x, y: y, width: 720, height: 560)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = PointSheetOffscreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        try #require(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.orderBack(nil)
        if NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            close(window)
            throw PointSheetFixtureError.wouldIntersectDisplay
        }
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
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
