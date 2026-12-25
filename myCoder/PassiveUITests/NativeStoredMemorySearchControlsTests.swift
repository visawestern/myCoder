import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderUI

@MainActor @Observable
fileprivate final class StoredMemorySearchFixture {
    var draft = StoredMemorySearchDraft()
    var submitted: [PassiveStoredMemorySearchQuery] = []

    func edit(_ text: String) { draft.setText(text) }

    func submit(_ query: PassiveStoredMemorySearchQuery, visit: UUID) {
        guard draft.accepts(query, presentedVisit: visit) else { return }
        submitted.append(query)
    }
}

@MainActor
fileprivate final class StoredMemorySearchButtonReceipt {
    var actions: [UUID: PrimitiveButtonStyleConfiguration] = [:]
}

fileprivate struct StoredMemorySearchCaptureStyle: PrimitiveButtonStyle {
    let visit: UUID
    let receipt: StoredMemorySearchButtonReceipt
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { receipt.actions[visit] = configuration }
    }
}

fileprivate struct StoredMemorySearchFixtureView: View {
    let fixture: StoredMemorySearchFixture
    let receipt: StoredMemorySearchButtonReceipt

    var body: some View {
        StoredMemorySearchControls(draft: fixture.draft, canSearch: true, language: .english,
            style: StoredMemorySearchCaptureStyle(visit: fixture.draft.visit, receipt: receipt),
            onEdit: fixture.edit, onSearch: fixture.submit)
            .frame(width: 320)
            .padding(12)
            .environment(\.interfaceFontScale, 1)
    }
}

fileprivate final class StoredMemorySearchFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted explicit stored-memory search controls", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_STORED_PROJECT_MEMORY"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeStoredMemorySearchControlsTests {
    @Test("Actual manual Button uses the exact draft visit; stale and invalid actions cannot submit")
    func explicitSearch() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = StoredMemorySearchFixture()
        let receipt = StoredMemorySearchButtonReceipt()
        let literal = "literal %_ é"
        fixture.edit(literal)
        let firstVisit = fixture.draft.visit
        let window = mount(StoredMemorySearchFixtureView(fixture: fixture, receipt: receipt))
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try await wait(window) { receipt.actions[firstVisit] != nil }
        #expect(fixture.submitted.isEmpty)
        let first = try #require(receipt.actions[firstVisit])
        first.trigger()
        #expect(fixture.submitted.map(\.literal) == [literal])
        fixture.edit(literal.decomposedStringWithCanonicalMapping)
        let aliasVisit = fixture.draft.visit
        fixture.edit(literal)
        let returnedVisit = fixture.draft.visit
        #expect(firstVisit != aliasVisit && firstVisit != returnedVisit && aliasVisit != returnedVisit)
        first.trigger()
        #expect(fixture.submitted.map(\.literal) == [literal])
        try await wait(window) { receipt.actions[returnedVisit] != nil }
        let current = try #require(receipt.actions[returnedVisit])
        current.trigger()
        #expect(fixture.submitted.map(\.literal) == [literal, literal])
        fixture.draft.invalidate()
        current.trigger()
        #expect(fixture.draft.text.isEmpty && fixture.submitted.count == 2)
        fixture.edit("  ")
        let invalid = fixture.draft.visit
        try await wait(window) { receipt.actions[invalid] != nil }
        receipt.actions[invalid]?.trigger()
        #expect(fixture.draft.query == nil && fixture.submitted.count == 2)
        fixture.edit("new task")
        let fresh = fixture.draft.visit
        try await wait(window) { receipt.actions[fresh] != nil }
        receipt.actions[fresh]?.trigger()
        #expect(fixture.submitted.map(\.literal) == [literal, literal, "new task"])
    }

    private func mount<V: View>(_ content: V) -> NSWindow {
        let frame = NSRect(x: -20_000, y: -20_000, width: 420, height: 260)
        let window = StoredMemorySearchFixtureWindow(contentRect: frame, styleMask: [.borderless],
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

    private func wait(_ window: NSWindow, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}

@Suite("Stored literal search labels")
struct StoredMemorySearchLabelTests {
    @Test("Literal bounds and displayable empty state use distinct supported labels")
    func explicitLimitLabels() {
        let en = StoredMemorySearchLabels.localized(.english)
        let ru = StoredMemorySearchLabels.localized(.russian)
        #expect(en.action == "Search stored memory" && en.empty == "No displayable matches in the bounded search")
        #expect(ru.action == "Поиск в сохранённой памяти" && ru.empty == "В ограниченной выдаче нет отображаемых совпадений")
        for language in AppLanguage.allCases {
            let labels = StoredMemorySearchLabels.localized(language)
            #expect(!labels.placeholder.isEmpty && !labels.action.isEmpty && !labels.empty.isEmpty && !labels.notice.isEmpty)
            #expect(labels.action != labels.empty && labels.placeholder.contains("256"))
            #expect(labels.notice.contains("50"))
        }
    }
}
