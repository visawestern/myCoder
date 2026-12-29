import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("Personal Skills shelf native CRUD", .serialized, .timeLimit(.minutes(1)))
struct NativePersonalSkillNotesTests {
    @Test("Real controls create, reopen, edit, cancel deletion, and explicitly remove one literal personal note",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_INDEXED_SKILL_CATALOG"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
    func mountedCRUD() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let capture = Capture()
        let view = ScrollView {
            PersonalSkillNotesView(database: db, language: .english, fixture: .init(
                control: { control, action in capture.actions[control] = action },
                editor: { title, body in
                    capture.title = title
                    capture.body = body
                },
                deletionAdmitted: { capture.deletions += 1 }
            )).frame(width: 640)
        }
        let window = try mount(view)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try await click(.create, capture: capture, window: window)
        try await wait("new editor", window: window) { capture.title != nil && capture.body != nil }
        let name = try #require(capture.title)
        let text = try #require(capture.body)
        let literal = "Literal [example](https://example.invalid); no navigation."
        name.wrappedValue = "Synthetic note"
        text.wrappedValue = literal
        try await click(.save, capture: capture, window: window)
        try await wait("saved metadata row", window: window) {
            (try? db.listPersonalSkillNotes(query: "Synthetic", beforeID: nil,
                                             expectedGeneration: generation).summaries.count) == 1
        }
        let first = try #require(try db.listPersonalSkillNotes(query: "", beforeID: nil,
                                                               expectedGeneration: generation).summaries.first)
        capture.title = nil
        capture.body = nil
        try await click(.open(first.id), capture: capture, window: window)
        try await wait("exact literal editor binding", window: window) { capture.body?.wrappedValue == literal }
        let edited = try #require(capture.body)
        edited.wrappedValue = "Edited literal text."
        try await click(.save, capture: capture, window: window)
        try await wait("committed edit", window: window) {
            (try? db.listPersonalSkillNotes(query: "", beforeID: nil,
                                             expectedGeneration: generation).summaries.first?.revision) == 2
        }
        let second = try #require(try db.listPersonalSkillNotes(query: "", beforeID: nil,
                                                                expectedGeneration: generation).summaries.first)
        #expect(second.stableID == first.stableID)
        capture.title = nil
        capture.body = nil
        try await click(.open(second.id), capture: capture, window: window)
        try await wait("reopened edited body", window: window) { capture.body?.wrappedValue == "Edited literal text." }
        try await click(.askDelete, capture: capture, window: window)
        try await wait("first confirmation visit", window: window) { capture.actions[.confirmDelete] != nil }
        let removedConfirmation = capture.actions.removeValue(forKey: .confirmDelete)
        let abandoned = try #require(removedConfirmation)
        try await click(.cancelDelete, capture: capture, window: window)
        #expect(capture.deletions == 0)
        #expect(try db.readPersonalSkillNote(second, expectedGeneration: generation).text == "Edited literal text.")
        try await click(.askDelete, capture: capture, window: window)
        try await wait("second confirmation visit", window: window) { capture.actions[.confirmDelete] != nil }
        abandoned.trigger()
        #expect(capture.deletions == 0)
        try await click(.confirmDelete, capture: capture, window: window)
        #expect(capture.deletions == 1)
        try await wait("confirmed deletion", window: window) {
            (try? db.listPersonalSkillNotes(query: "", beforeID: nil,
                                             expectedGeneration: generation).summaries.isEmpty) == true
        }
    }

    @MainActor private final class Capture {
        var actions: [PersonalSkillNoteControl: PrimitiveButtonStyleConfiguration] = [:]
        var title: Binding<String>?
        var body: Binding<String>?
        var deletions = 0
    }

    @MainActor private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// - Input: real Skills personal shelf with synthetic dependencies.
    /// - Output: an alpha-zero native window verified entirely off display.
    /// - What: never focuses, clicks, or observes the user's screen.
    /// - Dependencies: non-key AppKit hosting.
    private func mount<V: SwiftUI.View>(_ view: V) throws -> NSWindow {
        let x = (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 20_000
        let y = (NSScreen.screens.map(\.frame.minY).min() ?? 0) - 20_000
        let frame = NSRect(x: x, y: y, width: 680, height: 760)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = OffscreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        let hidden = { NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) } }
        guard hidden() else {
            window.contentView = nil
            window.close()
            throw FixtureError.visible
        }
        window.orderBack(nil)
        guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow, hidden() else {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            throw FixtureError.visible
        }
        return window
    }

    private enum FixtureError: Error { case visible }

    /// - Input: named control actually mounted in the isolated window.
    /// - Output: activation through its real SwiftUI configuration.
    /// - What: waits for a fresh control; no mouse or keyboard events are generated.
    /// - Dependencies: production button action and fixture observation.
    private func click(_ control: PersonalSkillNoteControl, capture: Capture, window: NSWindow) async throws {
        try await wait("mounted \(control)", window: window) { capture.actions[control] != nil }
        let removedControl = capture.actions.removeValue(forKey: control)
        let action = try #require(removedControl)
        action.trigger()
    }

    /// - Input: native phase and the exact observed predicate.
    /// - Output: bounded success or a labelled test failure.
    /// - What: only forces layout of the alpha-zero window.
    /// - Dependencies: continuous clock and local view presentation.
    private func wait(_ phase: String, window: NSWindow, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if ready() { return }
        } while ContinuousClock.now < deadline
        try #require(ready(), "Personal note stage: \(phase)")
    }
}
