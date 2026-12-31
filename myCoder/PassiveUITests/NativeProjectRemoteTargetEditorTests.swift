import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Mounted passive project remote editor", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_REMOTE_TARGET_EDITOR"] == "1"))
struct NativeProjectRemoteTargetEditorTests {
    private typealias Action = ProjectRemoteTargetEditorNativeFixture.Control

    @Test("Actual Add, Save, Edit, Remove and Confirm buttons manipulate only private passive metadata")
    func mountedControls() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-native-remote-editor"))
        let entry = ProjectRegistryEntry(path: "/synthetic/native-remote", name: "Synthetic project")
        try db.insertProject(id: entry.id, name: entry.name, path: entry.path, stableId: "native-synthetic")
        let row = try #require(WindowProjectRemoteTargetSettingsRow.load(database: bridge).first)
        #expect(row.entry.path == entry.path)
        let session = ProjectRemoteTargetEditorSession(row: row, database: bridge, language: .english)
        let controls = CapturedControls()
        let fixture = ProjectRemoteTargetEditorNativeFixture(
            palette: .init(surface: .white, textSecondary: .black, textMuted: .gray, warning: .orange, error: .red),
            capture: { control, enabled, config in controls.values[control] = (enabled, config) })
        let root = ProjectRemoteTargetEditorSheet(session: session, fixture: fixture)
        let frame = NSRect(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                           y: (screens.map(\.frame.minY).min() ?? 0) - 20_000, width: 900, height: 900)
        let previousKey = NSApp.keyWindow
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: root)
        window.setFrameOrigin(frame.origin)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            session.close()
        }
        try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.orderBack(nil)
        try #require(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow
                     && NSApp.keyWindow === previousKey && screens.allSatisfy { !$0.frame.intersects(window.frame) })
        try await wait("mounted first page and actual Add", window) {
            session.page?.records.isEmpty == true && controls.values[.add]?.enabled == true
        }
        let add = try #require(controls.values[.add])
        add.configuration.trigger()
        try await wait("actual Save control", window) {
            guard let formID = session.formID else { return false }
            return controls.values[.save(formID)]?.enabled == true
        }
        let addID = try #require(session.formID)
        let digest = try #require(ProjectRemoteTargetFingerprint.render(Data(repeating: 6, count: 32)))
        session.draft = .init(host: "fixture.example", login: "fixture", port: "22",
                              remoteRoot: "/srv/original", fingerprint: digest)
        try #require(controls.values[.save(addID)]).configuration.trigger()
        try await wait("committed record and real edit control", window) {
            guard let record = session.page?.records.first else { return false }
            return !session.formVisible && controls.values[.edit(record.target.id, record.target.revision)]?.enabled == true
        }
        let original = try #require(session.page?.records.first)
        try #require(controls.values[.edit(original.target.id, original.target.revision)]).configuration.trigger()
        try await wait("edit Save control", window) {
            guard let formID = session.formID else { return false }
            return session.editing == original && controls.values[.save(formID)]?.enabled == true
        }
        let editID = try #require(session.formID)
        session.draft.remoteRoot = "/srv/revised"
        try #require(controls.values[.save(editID)]).configuration.trigger()
        try await wait("revision and real removal control", window) {
            session.page?.records.first?.target.revision == 2 && !session.formVisible
                && controls.values[.remove(original.target.id, 2)]?.enabled == true
        }
        let updated = try #require(session.page?.records.first)
        #expect(updated.target.id == original.target.id)
        try #require(controls.values[.remove(updated.target.id, updated.target.revision)]).configuration.trigger()
        try await wait("explicit removal confirmation mounted", window) {
            guard let proposalID = session.revokeID else { return false }
            return session.pendingRevoke == updated
                && controls.values[.confirmRemove(updated.target.id, proposalID)]?.enabled == true
        }
        let proposalID = try #require(session.revokeID)
        let check = try WindowProjectRemoteTargetRegistry(row: row, database: bridge)
        #expect(try check.page().records == [updated])
        try #require(controls.values[.confirmRemove(updated.target.id, proposalID)]).configuration.trigger()
        try await wait("confirmed removal only", window) {
            session.page?.records.isEmpty == true && session.pendingRevoke == nil
        }
        #expect(try check.page().records.isEmpty)
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow)
    }

    private final class CapturedControls {
        var values: [Action: (enabled: Bool, configuration: PrimitiveButtonStyleConfiguration)] = [:]
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func wait(_ phase: String, _ window: NSWindow, until ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if ready() { return }
        } while ContinuousClock.now < end
        try #require(ready(), "Remote metadata editor: \(phase)")
    }
}
