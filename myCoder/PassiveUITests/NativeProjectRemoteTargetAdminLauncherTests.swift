import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Mounted passive Admin remote launcher and actual editor content", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_REMOTE_TARGET_EDITOR"] == "1"))
struct NativeProjectRemoteTargetAdminLauncherTests {
    private typealias EditorControl = ProjectRemoteTargetEditorNativeFixture.Control

    @Test("The actual Admin metadata button opens its retained row's real editor content without a system sheet")
    func mountedAdminLauncher() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: URL(fileURLWithPath: "/synthetic-admin-launcher"))
        try #require(bridge.db.isInMemory && bridge.db.dbPath == ":memory:")
        let a = "/synthetic/admin-original", b = "/synthetic/admin-other"
        try bridge.db.insertProject(id: a, name: "Original row", path: a, stableId: "admin-original")
        try bridge.db.insertProject(id: b, name: "Other row", path: b, stableId: "admin-other")
        let rows = WindowProjectRemoteTargetSettingsRow.load(database: bridge)
        let displayed = try #require(rows.first { $0.id == Data(a.utf8) })
        let foreign = try #require(rows.first { $0.id == Data(b.utf8) })
        let foreignEditor = try WindowProjectRemoteTargetRegistry(row: foreign, database: bridge)
        let pin = try #require(ProjectRemoteTargetFingerprint.render(Data(repeating: 7, count: 32)))
        let draft = ProjectRemoteTargetEditorDraft(host: "fixture.example", login: "fixture", port: "22",
                                                 remoteRoot: "/srv/original", fingerprint: pin)
        let foreignRecord = try foreignEditor.add(try #require(draft.validated()))
        let controls = CapturedControls()
        let state = MountedState(bridge: bridge)
        let launcher = ProjectRemoteTargetAdminLauncherFixture(iconColor: .blue,
            capture: { enabled, configuration in controls.launcher = (enabled, configuration) })
        let editor = ProjectRemoteTargetEditorNativeFixture(
            palette: .init(surface: .white, textSecondary: .black, textMuted: .gray, warning: .orange, error: .red),
            capture: { control, enabled, configuration in controls.editor[control] = (enabled, configuration) })
        let view = Content(state: state, row: displayed, launcher: launcher, editor: editor)
        let frame = NSRect(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                           y: (screens.map(\.frame.minY).min() ?? 0) - 20_000, width: 900, height: 900)
        let previousKey = NSApp.keyWindow
        let oldSheets = Set(NSApp.windows.flatMap { $0.sheets }.map(ObjectIdentifier.init))
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(frame.origin)
        defer {
            state.selected?.close()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.orderBack(nil)
        try #require(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow
                     && NSApp.keyWindow === previousKey && screens.allSatisfy { !$0.frame.intersects(window.frame) })
        try await wait("real Admin launcher", window) { controls.launcher?.enabled == true }
        let oldAction = try #require(controls.launcher).configuration
        // A stale captured gesture still consults live deletion admission.
        state.deletionInProgress = true
        try await wait("deletion disables real launcher", window) { controls.launcher?.enabled == false }
        oldAction.trigger()
        #expect(state.selected == nil)
        state.deletionInProgress = false
        try await wait("deletion ends", window) { controls.launcher?.enabled == true }
        try #require(controls.launcher).configuration.trigger()
        try await wait("same editor binding also supplies mounted real sheet content", window) {
            state.selected?.page?.records.isEmpty == true && controls.editor[.add]?.enabled == true
        }
        let selected = try #require(state.selected)
        #expect(selected.projectName == "Original row" && selected.projectRoot == a)
        try #require(controls.editor[.add]).configuration.trigger()
        try await wait("actual editor Add opened local form", window) {
            guard let id = selected.formID else { return false }
            return controls.editor[.save(id)]?.enabled == true
        }
        let form = try #require(selected.formID)
        selected.draft = draft
        try #require(controls.editor[.save(form)]).configuration.trigger()
        try await wait("actual Save commits only original project", window) {
            !selected.busy && selected.page?.records.count == 1 && !selected.formVisible
        }
        let first = try #require(selected.page?.records.first)
        let original = try WindowProjectRemoteTargetRegistry(row: displayed, database: bridge)
        #expect(try original.page().records == [first])
        #expect(try foreignEditor.page().records == [foreignRecord])
        state.selected = nil
        try await wait("sheet content disappeared and old visit closed", window) { !selected.canInteract && selected.page == nil }
        // First-click original row must refuse after same-looking project replacement.
        try bridge.db.reset()
        try bridge.db.insertProject(id: a, name: "Original row", path: a, stableId: "replacement")
        try #require(controls.launcher).configuration.trigger()
        try await wait("actual stale Admin gesture presents safe unavailable editor", window) {
            state.selected?.failure == .stale && state.selected?.requiresReopen == true
        }
        #expect(state.selected?.page == nil && state.selected?.canModify == false)
        let replacement = try #require(WindowProjectRemoteTargetSettingsRow.load(database: bridge).first)
        let fresh = try WindowProjectRemoteTargetRegistry(row: replacement, database: bridge)
        #expect(try fresh.page().records.isEmpty)
        #expect(window.sheets.isEmpty && NSApp.keyWindow === previousKey && !window.isKeyWindow)
        #expect(Set(NSApp.windows.flatMap { $0.sheets }.map(ObjectIdentifier.init)) == oldSheets)
    }

    @MainActor @Observable fileprivate final class MountedState {
        let bridge: DatabaseBridge
        var deletionInProgress = false
        var selected: ProjectRemoteTargetEditorSession?
        init(bridge: DatabaseBridge) { self.bridge = bridge }
    }

    private final class CapturedControls {
        var launcher: (enabled: Bool, configuration: PrimitiveButtonStyleConfiguration)?
        var editor: [EditorControl: (enabled: Bool, configuration: PrimitiveButtonStyleConfiguration)] = [:]
    }

    @MainActor private struct Content: View {
        @Bindable var state: MountedState
        let row: WindowProjectRemoteTargetSettingsRow
        let launcher: ProjectRemoteTargetAdminLauncherFixture
        let editor: ProjectRemoteTargetEditorNativeFixture
        var body: some View {
            VStack {
                ProjectRemoteTargetAdminLauncher(row: row, database: { state.bridge }, language: { .english },
                    deletionInProgress: $state.deletionInProgress, editor: $state.selected, fixture: launcher)
                // Production uses the same binding in .sheet(item:). Mount
                // its actual content inline here, so the test cannot open or
                // focus a system sheet on the owner's desktop.
                if let selected = state.selected {
                    ProjectRemoteTargetEditorSheet(session: selected, fixture: editor).id(selected.id)
                }
            }
        }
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
        try #require(ready(), "Admin remote metadata QA: \(phase)")
    }
}
