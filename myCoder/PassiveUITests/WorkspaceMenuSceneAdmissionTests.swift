import AppKit
import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Existing menu endpoints with synthetic scene admission. No provider,
/// project, system pasteboard, remote service, or user settings are involved.
@MainActor
@Suite("Ordinary workspace menu scene admission", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct WorkspaceMenuSceneAdmissionTests {
    @Test("Two native registrations sharing one process state still require their own scene admission")
    func sharedProcessWindowAdmission() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let suite = "mycoder-menu-fixture-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let originalLanguage = LocalizationRuntime.currentLanguage
        defer {
            defaults.removePersistentDomain(forName: suite)
            LocalizationRuntime.currentLanguage = originalLanguage
        }
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: FileManager.default.temporaryDirectory)
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        let a = makeWindow()
        let b = makeWindow()
        let foreign = makeWindow()
        defer { a.close(); b.close(); foreign.close() }
        let registry = AppWindowRegistry()
        _ = registry.register(window: a, state: state)
        let leaseB = registry.register(window: b, state: state)
        var allowed: NSWindow? = a
        var primary: NSWindow? = a
        var checked = 0
        let router = AppWindowCommandRouter(registry: registry, admitsScene: { window, owner in
            checked += 1
            return window === allowed && owner === state
        }, admitsSharedPresentation: { window, owner in
            window === primary && owner === state
        })

        // This is only an existing passive search visibility action.
        state.showSearch = false
        #expect(!router.perform(.showSearch, forKeyWindow: b))
        #expect(!router.perform(.showSearch, forKeyWindow: foreign))
        #expect(!router.perform(.showSearch, forKeyWindow: nil))
        #expect(!state.showSearch && checked == 1)
        #expect(router.perform(.showSearch, forKeyWindow: a))
        #expect(state.showSearch && checked == 2)
        state.showSearch = false

        allowed = b
        #expect(!router.perform(.showSearch, forKeyWindow: a))
        #expect(!state.showSearch)
        // B now matches the backend, but still must not open A's process modal.
        #expect(!router.perform(.showSearch, forKeyWindow: b))
        #expect(!state.showSearch)
        primary = b
        #expect(router.perform(.showSearch, forKeyWindow: b))
        #expect(state.showSearch)
        state.showSearch = false
        #expect(registry.unregister(leaseB))
        #expect(!router.perform(.showSearch, forKeyWindow: b))
        #expect(!state.showSearch)
        // Admission is rechecked against the actual window every time.
        #expect(checked == 5)
    }

    @Test("A mismatched or revoked scene cannot paste through either existing route")
    func pasteAdmissionBeforeEitherRoute() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let window = makeWindow()
        defer { window.close() }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("only synthetic fixture text", forType: .string))
        var inserted: [String] = []
        let coordinator = ChatPasteCoordinator(pasteboardProvider: { board },
            importHandler: { _ in false }, keyWindowCheck: { $0 === window })
        coordinator.register(store: MessageAttachmentStore(), onInsertText: { inserted.append($0) })
        var admitted = false
        var lookedUp = 0

        // The denial precedes even owner lookup.
        #expect(!WindowPasteMenu.perform(forKeyWindow: window, coordinatorForWindow: { _ in
            lookedUp += 1
            return coordinator
        }, isStillKey: { $0 === window }, admitsWindow: { _ in admitted }))
        #expect(lookedUp == 0 && inserted.isEmpty)

        admitted = true
        #expect(!WindowPasteMenu.perform(forKeyWindow: window, coordinatorForWindow: { _ in
            lookedUp += 1
            // A native callback invalidated the scene before dispatch.
            admitted = false
            return coordinator
        }, isStillKey: { $0 === window }, admitsWindow: { _ in admitted }))
        #expect(lookedUp == 1 && inserted.isEmpty)

        let recorder = TextActionRecorder(frame: window.contentLayoutRect)
        window.contentView = recorder
        try #require(window.makeFirstResponder(recorder))
        #expect(!WindowPasteMenu.perform(forKeyWindow: window, coordinatorForWindow: { _ in nil },
            isStillKey: { $0 === window }, admitsWindow: { _ in admitted }))
        #expect(recorder.invocations == 0)

        admitted = true
        #expect(!WindowPasteMenu.perform(forKeyWindow: window, coordinatorForWindow: { _ in
            admitted = false
            return nil
        }, isStillKey: { $0 === window }, admitsWindow: { _ in admitted }))
        #expect(recorder.invocations == 0)

        admitted = true
        #expect(WindowPasteMenu.perform(forKeyWindow: window, coordinatorForWindow: { _ in nil },
            isStillKey: { $0 === window }, admitsWindow: { _ in admitted }))
        #expect(recorder.invocations == 1 && inserted.isEmpty)
    }

    private final class TextActionRecorder: NSTextView {
        private(set) var invocations = 0
        override func paste(_ sender: Any?) { invocations += 1 }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
}
