import AppKit
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
import class SQLite.Connection
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Only counts synthetic SQL statements; no statement text is captured.
private final class MemoryControlSQLCount: Sendable {
    private let count = Mutex(0)
    func note() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

@MainActor
@Suite("Mounted stored-memory read authority", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_STORED_PROJECT_MEMORY"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeStoredMemoryReadControlTests {
    @Test("Retained latest and search controls never query after project ABA; fresh controls are one-use")
    func mountedControlsRejectStaleBackendVisit() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let (fixture, other) = try makeFixture()
        let first = fixture.scope
        let sql = try #require(fixture.bridge.db.db)
        let trace = MemoryControlSQLCount()
        sql.trace { _ in trace.note() }
        defer { sql.trace(nil) }
        let captures = Captures()
        let mount = Mount(Controls(fixture: fixture, captures: captures))
        defer { mount.close() }
        let initial = fixture.readVisit.id
        try await waitForControls(mount, captures, visit: initial)
        let oldLatest = try #require(captures.latest[initial])
        let oldSearch = try #require(captures.search[initial])
        #expect(trace.value == 0 && fixture.snapshot == nil)

        // Same local visit and selection ID after A -> B -> A. Only the
        // synchronously advanced backend epoch records the intervening visit.
        fixture.select(other)
        oldLatest.trigger()
        oldSearch.trigger()
        fixture.select(first)
        oldLatest.trigger()
        oldSearch.trigger()
        #expect(trace.value == 0 && fixture.snapshot == nil && fixture.requests.isEmpty)
        #expect(fixture.draft.text == "matching")

        fixture.readVisit.invalidate()
        let freshA = fixture.readVisit.id
        try await waitForControls(mount, captures, visit: freshA)
        let latest = try #require(captures.latest[freshA])
        latest.trigger()
        let afterLatest = trace.value
        #expect(afterLatest > 0 && fixture.requests == [first])
        let firstSnapshot = try #require(fixture.snapshot)
        #expect(firstSnapshot.search == nil && firstSnapshot.rows.map(\.preview) == ["matching-A"])
        #expect(firstSnapshot.rows.map(\.sourceMessageID) == ["source-a"])
        oldLatest.trigger()
        oldSearch.trigger()
        latest.trigger()
        #expect(trace.value == afterLatest && fixture.requests == [first])

        fixture.select(other)
        fixture.draft.setText("matching")
        fixture.readVisit.invalidate()
        let freshB = fixture.readVisit.id
        try await waitForControls(mount, captures, visit: freshB)
        let search = try #require(captures.search[freshB])
        search.trigger()
        let afterSearch = trace.value
        #expect(afterSearch > afterLatest && fixture.requests == [first, other])
        let otherSnapshot = try #require(fixture.snapshot)
        #expect(otherSnapshot.search?.literal == "matching" && otherSnapshot.rows.map(\.preview) == ["matching-B"])
        #expect(otherSnapshot.rows.map(\.sourceMessageID) == ["source-b"])
        #expect(!String(describing: otherSnapshot.rows).contains("PRIVATE-"))
        search.trigger()
        #expect(trace.value == afterSearch)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Admitted snapshot cannot be published across backend or literal-draft ABA")
    func delayedSnapshotRejectsABA() throws {
        let (fixture, other) = try makeFixture()
        let owner = try #require(fixture.receipt)
        let query = try #require(fixture.draft.query)
        let request = StoredMemoryPresentedRead(owner: owner,
            kind: .search(query, draftVisit: fixture.draft.visit))
        fixture.run(request)
        let captured = try #require(fixture.snapshot)

        // Admission rotates the control nonce; it does not invalidate the
        // already admitted request while all of its ownership facts hold.
        #expect(owner != fixture.receipt)
        #expect(request.accepts(captured, at: fixture.receipt, draft: fixture.draft))
        let first = fixture.scope
        fixture.select(other)
        #expect(!request.accepts(captured, at: fixture.receipt, draft: fixture.draft))
        fixture.select(first)
        #expect(!request.accepts(captured, at: fixture.receipt, draft: fixture.draft))

        let newOwner = try #require(fixture.receipt)
        let newRequest = StoredMemoryPresentedRead(owner: newOwner,
            kind: .search(query, draftVisit: fixture.draft.visit))
        fixture.run(newRequest)
        let current = try #require(fixture.snapshot)
        #expect(newRequest.accepts(current, at: fixture.receipt, draft: fixture.draft))
        fixture.draft.setText("other")
        fixture.draft.setText("matching")
        #expect(!newRequest.accepts(current, at: fixture.receipt, draft: fixture.draft))
    }

    private func makeFixture() throws -> (Fixture, PassiveRecordedFileJournalScope) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let a = try seed(db, sql, suffix: "a")
        let b = try seed(db, sql, suffix: "b")
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: a.projectRoot))
        return (Fixture(bridge: bridge, scope: a), b)
    }

    private func seed(_ db: DatabaseManager, _ sql: Connection, suffix: String)
        throws -> PassiveRecordedFileJournalScope {
        let root = "/synthetic/stored-memory-" + suffix
        let session = "session-" + suffix
        let source = "source-" + suffix
        try db.insertProject(id: root, name: root, path: root)
        try db.insertSession(id: session, projectId: root, title: session, directory: root)
        try db.insertMessage(id: source, sessionId: session, role: "user", content: "PRIVATE-SOURCE-" + suffix)
        let prefix = ProjectTableNamespace.tablePrefix(projectID: root)
        try ProjectMemoryStore.createSchema(sql, prefix: prefix)
        let store = ProjectMemoryStore(db: sql, prefix: prefix)
        try store.upsert(.init(id: "memory-" + suffix, projectID: root, kind: "decision",
            text: "matching-" + suffix.uppercased(), files: ["PRIVATE-FILE-" + suffix], tags: ["PRIVATE-TAG-" + suffix],
            sourceMessageID: source, createdAt: 1, updatedAt: 2))
        return try #require(PassiveRecordedFileJournalScope(sessionID: session, projectRoot: root, workspaceRoot: root))
    }

    private func waitForControls(_ mount: Mount, _ captures: Captures, visit: UUID) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if captures.latest[visit] != nil && captures.search[visit] != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        try #require(captures.latest[visit] != nil && captures.search[visit] != nil)
    }

    @MainActor @Observable
    fileprivate final class Fixture {
        let bridge: DatabaseBridge
        let sceneID = UUID()
        let selectionGeneration = UUID()
        var scope: PassiveRecordedFileJournalScope
        var backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        var readVisit = PassiveRecordedFileJournalReadVisit()
        var draft = StoredMemorySearchDraft()
        var requests: [PassiveRecordedFileJournalScope] = []
        var snapshot: PassiveStoredProjectMemory?

        init(bridge: DatabaseBridge, scope: PassiveRecordedFileJournalScope) {
            self.bridge = bridge
            self.scope = scope
            draft.setText("matching")
        }

        var receipt: PassiveRecordedFileJournalReadReceipt? {
            readVisit.receipt(sceneID: sceneID, selectionGeneration: selectionGeneration,
                backendVisit: backendVisit, scope: scope, generation: bridge.db.startupReadReceipt,
                bridgeIdentity: ObjectIdentifier(bridge))
        }

        func select(_ scope: PassiveRecordedFileJournalScope) {
            self.scope = scope
            backendVisit = .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: backendVisit.chatOwnershipEpoch + 1)
        }

        func run(_ request: StoredMemoryPresentedRead) {
            let current = receipt
            guard readVisit.consume(request.owner, current: current, hasPendingRead: false) else { return }
            if case .latest = request.kind { draft.invalidate() }
            guard request.isCurrent(at: receipt, draft: draft) else { return }
            let owner = request.owner.authority
            requests.append(owner.scope)
            do {
                let result = try bridge.db.readPassiveStoredProjectMemory(scope: owner.scope,
                    expectedGeneration: owner.generation, search: request.kind.query)
                let snapshot = try #require(result)
                if request.accepts(snapshot, at: receipt, draft: draft) { self.snapshot = snapshot }
            } catch {
                Issue.record("Unexpected synthetic stored-memory read failure: \(error)")
            }
        }
    }

    @MainActor
    private final class Captures {
        var latest: [UUID: PrimitiveButtonStyleConfiguration] = [:]
        var search: [UUID: PrimitiveButtonStyleConfiguration] = [:]
    }

    private struct CaptureStyle: PrimitiveButtonStyle {
        let visit: UUID
        let isSearch: Bool
        let captures: Captures

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear {
                if isSearch { captures.search[visit] = configuration }
                else { captures.latest[visit] = configuration }
            }
        }
    }

    private struct Controls: View {
        let fixture: Fixture
        let captures: Captures

        var body: some View {
            let presented = fixture.receipt
            let visit = fixture.readVisit.id
            VStack {
                PassiveRecordedFileJournalReadButton(title: "Read stored memory for this chat",
                    presented: presented, pending: false) {
                        fixture.run(.init(owner: $0, kind: .latest))
                    }
                    .buttonStyle(CaptureStyle(visit: visit, isSearch: false, captures: captures))
                StoredMemorySearchControls(draft: fixture.draft, canSearch: presented != nil, language: .english,
                    style: CaptureStyle(visit: visit, isSearch: true, captures: captures), onEdit: { _ in },
                    onSearch: { query, draftVisit in
                        guard let presented else { return }
                        fixture.run(.init(owner: presented, kind: .search(query, draftVisit: draftVisit)))
                    })
            }
            .id(visit)
        }
    }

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
