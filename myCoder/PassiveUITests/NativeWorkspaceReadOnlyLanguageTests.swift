import AppKit
import Foundation
import Observation
import SQLite
import SwiftUI
import Synchronization
import Testing
import Vision
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderUI

private final class SavedHistoryLocaleSQLCount: Sendable {
    private let count = Mutex(0)
    func note() { count.withLock { $0 += 1 } }
    func reset() { count.withLock { $0 = 0 } }
    var value: Int { count.withLock { $0 } }
}

@MainActor
@Observable
private final class SavedHistoryLocaleFixture {
    var language: AppLanguage = .russian
}

/// The actual mounted ordinary read-only center, explicit synthetic DB and
/// native owner. The in-memory bitmap oracle reads only this fixture's drawn
/// text with the local Vision framework, never an onscreen window or user data.
@MainActor
@Suite("Mounted saved-history presentation language", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                      && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspaceReadOnlyLanguageTests {
    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct LocaleMount: SwiftUI.View {
        let locale: SavedHistoryLocaleFixture
        let selection: WorkspaceSceneSelectionPresentation
        let panel: WorkspacePanelVisibilityPresentation
        let history: WorkspacePassiveVisualHistoryPresentation
        let bridge: DatabaseBridge
        let backend: WorkspaceSceneSelectionSnapshot

        var body: some SwiftUI.View {
            WorkspaceReadOnlySceneCenter(selectionOwner: selection, panelOwner: panel, historyOwner: history,
                sceneID: panel.ownerID, bridge: bridge,
                snapshot: selection.displayed(backend: backend, isPrimary: false), language: locale.language)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .background {
                    WorkspacePanelVisibilityWindowAttachment(owner: panel)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }

    @Test("Russian to English mounted saved labels change without a new read, page or scroll position")
    func currentPresentationLanguageWithoutReload() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let root = "/synthetic/locale-read-only"
        let chat = "locale-chat"
        try db.insertProject(id: "locale-project", name: "Fixture", path: root)
        try db.insertSession(id: chat, projectId: "locale-project", title: "Fixture", directory: root)
        try db.insertMessage(id: "locale-question", sessionId: chat, role: "user", content: "Synthetic question")
        for index in 0..<24 {
            try db.insertMessage(id: "locale-reply-\(index)", sessionId: chat, role: "assistant",
                                 content: "Synthetic answer \(index)")
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let counter = SavedHistoryLocaleSQLCount()
        sql.trace { _ in counter.note() } // Count statements only; never log SQL or payload.
        defer { sql.trace(nil) }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let backend = WorkspaceSceneSelectionSnapshot(
            scope: .init(projectID: nil, projectPath: nil, chatID: nil, chatDirectory: nil),
            projectTitle: nil, chatTitle: nil)
        let selected = WorkspaceSceneSelectionSnapshot(
            scope: .init(projectID: "locale-project", projectPath: root, chatID: chat, chatDirectory: root),
            projectTitle: "Fixture project", chatTitle: "Fixture saved chat")
        let panel = WorkspacePanelVisibilityPresentation(ownerID: UUID())
        let local = WorkspaceSceneSelectionPresentation(ownerID: panel.ownerID, bridge: bridge, initial: selected)
        let history = WorkspacePassiveVisualHistoryPresentation(ownerID: panel.ownerID, bridge: bridge)
        let locale = SavedHistoryLocaleFixture()
        let host = NSHostingView(rootView: LocaleMount(locale: locale, selection: local, panel: panel,
                                                        history: history, bridge: bridge, backend: backend))
        let frame = NSRect(x: -20_000, y: -20_000, width: 1_200, height: 500)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.backgroundColor = .white
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        try await waitStage(host, window: window, "Actual mounted saved rows before locale change") {
            guard let scope = history.selection?.scope else { return false }
            return !visibleRows(host, window: window, scope: scope).isEmpty
        }
        let read = try #require(history.selection)
        let visit = try #require(local.selection)
        let nativeID = try #require(panel.livePresentationID)
        try #require(counter.value > 0, "The actual mounted page must execute SQL before the zero-read comparison")
        let source = try #require(history.source(sceneID: panel.ownerID, bridge: bridge))
        let openingValue = try source.open(scope: read.scope)
        let stamp = try #require(openingValue)
        #expect(try source.isCurrent(opening: stamp, currentScope: read.scope))

        let scroll = try #require(previewScroll(host, window: window, scope: read.scope))
        let clip = scroll.contentView
        let document = try #require(scroll.documentView)
        let maximum = max(0, document.frame.height - clip.bounds.height)
        try #require(maximum > 100)
        clip.scroll(to: .init(x: clip.bounds.minX, y: 72))
        scroll.reflectScrolledClipView(clip)
        for _ in 0..<6 { try await layout(host, window: window) }
        let languages = try recognitionLanguages()
        let russian = try await waitTitle(host, window: window, languages: languages, language: .russian)
        #expect(russian.contains("только чтение"))
        #expect(!russian.contains("saved history"))
        for _ in 0..<4 { try await layout(host, window: window) }
        let oldOrigin = clip.bounds.origin
        try #require(oldOrigin.y > 0)
        let oldRows = visibleRows(host, window: window, scope: read.scope)
        try #require(!oldRows.isEmpty)

        counter.reset()
        locale.language = .english
        let english = try await waitTitle(host, window: window, languages: languages, language: .english)
        #expect(english.contains("saved history"))
        #expect(!english.contains("только чтение"))
        for _ in 0..<4 { try await layout(host, window: window) }

        #expect(counter.value == 0)
        #expect(history.selection == read && local.selection == visit && panel.livePresentationID == nativeID)
        #expect(history.source(sceneID: panel.ownerID, bridge: bridge) === source)
        #expect(history.isCurrent(read, sceneID: panel.ownerID, bridge: bridge))
        #expect(db.startupReadReceipt == generation)
        #expect(previewScroll(host, window: window, scope: read.scope) === scroll)
        #expect(scroll.contentView === clip && scroll.documentView === document)
        #expect(clip.bounds.origin == oldOrigin)
        #expect(visibleRows(host, window: window, scope: read.scope) == oldRows)
        sql.trace(nil)
        #expect(try source.isCurrent(opening: stamp, currentScope: read.scope))
        #expect(!local.allowsActiveBackend(backend: backend, sceneID: panel.ownerID, bridge: bridge, isPrimary: false))
    }

    private func recognitionLanguages() throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let russian = try #require(supported.first { $0.lowercased().hasPrefix("ru") },
                                   "Local Vision does not provide Russian text recognition")
        let english = try #require(supported.first { $0.lowercased().hasPrefix("en") },
                                   "Local Vision does not provide English text recognition")
        return [russian, english]
    }

    private func recognizeMountedText(_ host: NSView, languages: [String]) throws -> String {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ").lowercased()
    }

    private func waitTitle(_ host: NSView, window: NSWindow, languages: [String], language: AppLanguage)
        async throws -> String {
        let expected = language == .russian ? "только чтение" : "saved history"
        let deadline = ContinuousClock.now + .seconds(5)
        var recognized = ""
        repeat {
            try await layout(host, window: window)
            recognized = try recognizeMountedText(host, languages: languages)
            if recognized.contains(expected) { return recognized }
        } while ContinuousClock.now < deadline
        try #require(recognized.contains(expected),
                     "Expected mounted \(expected) text; local bitmap contained: \(recognized.prefix(240))")
        return recognized
    }

    private func visibleRows(_ view: NSView, window: NSWindow, scope: PassiveVisualHistoryScope) -> Set<Data> {
        var rows = Set<Data>()
        if let marker = view as? NativePassiveVisualHistoryRowMarkerView, marker.window === window,
           let identity = marker.identity, identity.scope == scope,
           let scroll = marker.enclosingScrollView, let document = scroll.documentView,
           marker.isDescendant(of: document), !marker.isHiddenOrHasHiddenAncestor {
            let intersection = marker.convert(marker.bounds, to: scroll.contentView).intersection(scroll.contentView.bounds)
            if intersection.width > 0 && intersection.height > 0 { rows.insert(identity.messageID) }
        }
        for child in view.subviews { rows.formUnion(visibleRows(child, window: window, scope: scope)) }
        return rows
    }

    private func previewScroll(_ view: NSView, window: NSWindow, scope: PassiveVisualHistoryScope) -> NSScrollView? {
        if let marker = view as? NativePassiveVisualHistoryRowMarkerView, marker.window === window,
           marker.identity?.scope == scope, let scroll = marker.enclosingScrollView,
           let document = scroll.documentView, marker.isDescendant(of: document),
           !marker.isHiddenOrHasHiddenAncestor {
            return scroll
        }
        for child in view.subviews {
            if let scroll = previewScroll(child, window: window, scope: scope) { return scroll }
        }
        return nil
    }

    private func waitStage(_ host: NSView, window: NSWindow, _ stage: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if predicate() { return }
            try await layout(host, window: window)
        } while ContinuousClock.now < deadline
        try #require(predicate(), "Saved history language stage: \(stage)")
    }

    private func layout(_ host: NSView, window: NSWindow) async throws {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
}
