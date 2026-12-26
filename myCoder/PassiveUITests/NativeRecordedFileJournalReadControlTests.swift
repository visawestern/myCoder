import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import Synchronization
import class SQLite.Connection
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

// Counts only statements in this in-memory fixture; no SQL or payload is retained.
private final class JournalControlSQLCount: Sendable {
    private let count = Mutex(0)
    func note() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

/// Mounted actual passive read Button, using the same one-use receipt gate
/// as the real journal panel. No AppState, real user database or active action.
@MainActor
@Suite("Mounted recorded journal manual read authority", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_RECORDED_FILE_JOURNAL"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeRecordedFileJournalReadControlTests {
    @Test("A mounted manual journal Button cannot read the successor scope or a returned selection")
    func staleManualJournalControl() async throws {
        try requireSyntheticHost()
        let (fixture, firstScope, otherScope) = try makeManualReadFixture()
        let sql = try #require(fixture.bridge.db.db)
        let trace = JournalControlSQLCount()
        sql.trace { _ in trace.note() }
        defer { sql.trace(nil) }
        let captures = JournalButtonCaptures()
        let mount = Mount(JournalReadControlContent(fixture: fixture, captures: captures))
        defer { mount.close() }
        let initial = fixture.readVisit.id
        try await waitForControl(mount, captures: captures, visit: initial)
        let stale = try #require(captures.actions[initial])
        #expect(fixture.reads.isEmpty && trace.value == 0)

        // Change the actual selection facts before SwiftUI can replace its old
        // controls. Even the same display and selection UUID after ABA cannot
        // borrow the obsolete Button when its actual backend visit has changed.
        fixture.select(otherScope, rotateSelection: false)
        stale.trigger()
        #expect(fixture.reads.isEmpty && fixture.paths.isEmpty && trace.value == 0)
        fixture.select(firstScope, rotateSelection: false)
        stale.trigger()
        #expect(fixture.reads.isEmpty && fixture.paths.isEmpty && trace.value == 0)

        fixture.readVisit.invalidate()
        let returned = fixture.readVisit.id
        try await waitForControl(mount, captures: captures, visit: returned)
        let fresh = try #require(captures.actions[returned])
        fixture.pending = true
        fresh.trigger()
        #expect(fixture.reads.isEmpty && trace.value == 0)
        fixture.pending = false
        fresh.trigger()
        let afterFirst = trace.value
        #expect(afterFirst > 0 && fixture.reads == [firstScope] && fixture.paths == ["a.swift"])
        stale.trigger()
        fresh.trigger()
        #expect(fixture.reads == [firstScope] && fixture.paths == ["a.swift"] && trace.value == afterFirst)

        fixture.select(otherScope)
        fixture.readVisit.invalidate()
        let other = fixture.readVisit.id
        try await waitForControl(mount, captures: captures, visit: other)
        let freshOther = try #require(captures.actions[other])
        freshOther.trigger()
        #expect(trace.value > afterFirst && fixture.reads == [firstScope, otherScope] && fixture.paths == ["b.swift"])
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func makeManualReadFixture() throws -> (JournalReadFixture, PassiveRecordedFileJournalScope,
                                                      PassiveRecordedFileJournalScope) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let root = "/synthetic/journal-button"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        let a = try #require(PassiveRecordedFileJournalScope(sessionID: "archived-a",
            projectRoot: root, workspaceRoot: root))
        let b = try #require(PassiveRecordedFileJournalScope(sessionID: "archived-b",
            projectRoot: root, workspaceRoot: root))
        try db.insertSession(id: a.sessionID, projectId: root, title: "A", directory: root)
        try db.insertSession(id: b.sessionID, projectId: root, title: "B", directory: root)
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE "\(table)" (
                id TEXT PRIMARY KEY, session_id TEXT NOT NULL, action_type TEXT NOT NULL,
                target_path TEXT, snapshot_id TEXT, metadata TEXT, created_at INTEGER NOT NULL,
                can_undo INTEGER NOT NULL)
            """)
        try sql.execute("""
            INSERT INTO "\(table)" VALUES
                ('record-a', 'archived-a', 'edit_file', '/synthetic/journal-button/a.swift', NULL, NULL, 1, 1),
                ('record-b', 'archived-b', 'edit_file', '/synthetic/journal-button/b.swift', NULL, NULL, 2, 1)
            """)
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        return (JournalReadFixture(bridge: bridge, scope: a), a, b)
    }

    private func waitForControl(_ mount: Mount, captures: JournalButtonCaptures, visit: UUID) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if captures.actions[visit] != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        try #require(captures.actions[visit] != nil)
    }

    @MainActor @Observable
    fileprivate final class JournalReadFixture {
        let bridge: DatabaseBridge
        let sceneID = UUID()
        var scope: PassiveRecordedFileJournalScope
        var selectionGeneration = UUID()
        var backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        var readVisit = PassiveRecordedFileJournalReadVisit()
        var pending = false
        var reads: [PassiveRecordedFileJournalScope] = []
        var paths: [String] = []

        init(bridge: DatabaseBridge, scope: PassiveRecordedFileJournalScope) {
            self.bridge = bridge
            self.scope = scope
        }

        var presented: PassiveRecordedFileJournalReadReceipt? {
            readVisit.receipt(sceneID: sceneID, selectionGeneration: selectionGeneration,
                backendVisit: backendVisit, scope: scope, generation: bridge.db.startupReadReceipt,
                bridgeIdentity: ObjectIdentifier(bridge))
        }

        func select(_ scope: PassiveRecordedFileJournalScope, rotateSelection: Bool = true) {
            self.scope = scope
            backendVisit = .init(projectOwnershipEpoch: backendVisit.projectOwnershipEpoch,
                                 chatOwnershipEpoch: backendVisit.chatOwnershipEpoch + 1)
            if rotateSelection { selectionGeneration = UUID() }
        }

        func read(_ receipt: PassiveRecordedFileJournalReadReceipt) {
            let current = presented
            guard readVisit.consume(receipt, current: current, hasPendingRead: pending) else { return }
            let authority = receipt.authority
            reads.append(authority.scope)
            do {
                let result = try bridge.db.readPassiveRecordedFileJournal(scope: authority.scope,
                    expectedGeneration: authority.generation)
                let snapshot = try #require(result)
                paths = snapshot.rows.map(\.displayPath)
            } catch {
                Issue.record("Unexpected synthetic journal read failure: \(error)")
            }
        }
    }

    @MainActor
    private final class JournalButtonCaptures {
        var actions: [UUID: PrimitiveButtonStyleConfiguration] = [:]
    }

    private struct JournalButtonStyle: PrimitiveButtonStyle {
        let visit: UUID
        let captures: JournalButtonCaptures

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { captures.actions[visit] = configuration }
        }
    }

    private struct JournalReadControlContent: View {
        let fixture: JournalReadFixture
        let captures: JournalButtonCaptures

        var body: some View {
            PassiveRecordedFileJournalReadButton(title: "Read recorded file journal",
                presented: fixture.presented, pending: fixture.pending, onRead: fixture.read)
                .buttonStyle(JournalButtonStyle(visit: fixture.readVisit.id, captures: captures))
                .id(fixture.readVisit.id)
        }
    }

    private func requireSyntheticHost() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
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
