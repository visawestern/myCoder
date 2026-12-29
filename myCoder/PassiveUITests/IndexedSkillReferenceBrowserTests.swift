import AppKit
import Foundation
import SwiftUI
import Testing
import class SQLite.Connection
import SQLite3
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@MainActor
@Suite("SQLite skill catalog browser", .serialized, .timeLimit(.minutes(1)))
struct IndexedSkillReferenceBrowserTests {
    @Test("Real local metadata pages, stale controls and two exact editions read bodies only on disclosure")
    func indexedPagingAndDisclosure() async throws {
        let fixture = try seed()
        let browser = SkillCatalogIndexBrowser(database: fixture.db)
        let changes = fixture.sql.totalChanges
        browser.search()
        try await wait("first page") { browser.pageStatus == .ready }
        let first = try #require(browser.page)
        try #require(first.hits.count == 24 && first.nextCursor != nil)
        let original = browser.pageRevision, head = try #require(first.hits.first)
        #expect(head.guideID == fixture.guide && head.editionID == fixture.newID)
        #expect(browser.bodies.isEmpty && browser.previewIDs.isEmpty)
        browser.navigatePage(forward: true, presented: original)
        try await wait("second page") { browser.pageStatus == .ready }
        let second = try #require(browser.page)
        #expect(second.hits.count == 2 && second.nextCursor == nil)
        #expect(Set(first.hits.map(\.editionID)).isDisjoint(with: second.hits.map(\.editionID)))
        browser.togglePreview(head.editionID, inHistory: false, presented: original)
        #expect(browser.previewIDs.isEmpty && browser.bodies.isEmpty)
        browser.navigatePage(forward: false, presented: browser.pageRevision)
        try await wait("return page") { browser.pageStatus == .ready }
        #expect(browser.page?.hits.map(\.editionID) == first.hits.map(\.editionID))

        let returned = browser.pageRevision
        browser.togglePreview(head.editionID, inHistory: false, presented: returned)
        try await wait("explicit guide preview") { browser.bodyStatus == .ready }
        #expect(browser.bodies.map(\.edition.editionID) == [fixture.newID])
        #expect(browser.bodies.first?.markdown == fixture.newText)
        #expect(browser.bodies.first?.edition.bodySHA256 == head.bodySHA256)
        browser.togglePreview(head.editionID, inHistory: false, presented: returned)
        #expect(browser.bodies.isEmpty && browser.previewIDs.isEmpty)

        browser.toggleHistory(head.editionID, presented: returned)
        try await wait("metadata-only history") { browser.historyStatus == .ready }
        let history = try #require(browser.history)
        #expect(history.editions.map(\.editionID) == [fixture.newID, fixture.oldID])
        #expect(history.editions.map(\.versionLabel) == ["2.0", "1.0"])
        let historyRevision = browser.historyRevision
        for item in history.editions { browser.toggleComparison(item.editionID, presented: historyRevision) }
        #expect(browser.canCompare && browser.bodies.isEmpty)
        browser.compare(presented: historyRevision)
        try await wait("two exact edition disclosures") { browser.bodyStatus == .ready }
        #expect(browser.bodies.map(\.edition.editionID) == [fixture.newID, fixture.oldID])
        #expect(browser.bodies.map(\.markdown) == [fixture.newText, fixture.oldText])

        browser.editHistoryVersion(to: "1.0")
        #expect(browser.history == nil && browser.bodies.isEmpty)
        browser.togglePreview(fixture.oldID, inHistory: true, presented: historyRevision)
        #expect(browser.previewIDs.isEmpty)
        browser.searchHistoryVersion()
        try await wait("exact older edition metadata") { browser.historyStatus == .ready }
        let exact = try #require(browser.exactEdition)
        #expect(exact.edition.editionID == fixture.oldID && !exact.edition.isCurrent)
        #expect(browser.historyHits.map(\.editionID) == [fixture.oldID] && browser.bodies.isEmpty)
        browser.togglePreview(fixture.oldID, inHistory: true, presented: browser.historyRevision)
        try await wait("exact older edition body") { browser.bodyStatus == .ready }
        #expect(browser.bodies.map(\.markdown) == [fixture.oldText])

        // The main version filter remains a current-head query, not old editions.
        browser.edit(\.version, to: "1.0")
        browser.search()
        try await wait("current-head version filter") { browser.pageStatus == .ready }
        #expect(browser.page?.hits.contains(where: { $0.editionID == fixture.oldID || $0.guideID == fixture.guide }) == false)
        browser.edit(\.version, to: "")
        browser.edit(\.text, to: "uniquesample")
        #expect(browser.page == nil && browser.history == nil && browser.bodies.isEmpty)
        browser.togglePreview(head.editionID, inHistory: false, presented: returned)
        browser.compare(presented: historyRevision)
        #expect(browser.previewIDs.isEmpty)
        browser.search()
        try await wait("filtered metadata") { browser.pageStatus == .ready }
        #expect(browser.page?.hits.map(\.editionID) == [fixture.newID])
        #expect(browser.bodies.isEmpty)
        #expect(fixture.sql.totalChanges == changes)
        // The same synthetic connection no longer supplies its prepared generation.
        fixture.db.db = fixture.sql
        #expect(browser.page == nil && browser.bodies.isEmpty)
        browser.togglePreview(head.editionID, inHistory: false, presented: browser.pageRevision)
        #expect(browser.previewIDs.isEmpty)
        browser.close()
    }

    @Test("An intervening local catalog edition invalidates prior metadata cursors and body disclosure")
    func catalogRevisionRevokesPriorActions() async throws {
        let fixture = try seed()
        let browser = SkillCatalogIndexBrowser(database: fixture.db)
        browser.search()
        try await wait("original catalog revision") { browser.pageStatus == .ready }
        let oldPage = try #require(browser.page)
        let oldRevision = browser.pageRevision
        let generation = try #require(fixture.db.startupReadReceipt)
        // Synthetic fixture import only; the browser remains a read-only consumer.
        try fixture.sql.execute("PRAGMA query_only = OFF")
        let imported = try fixture.db.importReviewedSkillEditions([
            proposal(fixture.guide, version: "3.0", summary: "New synthetic revision",
                     head: .replace(expectedEditionID: fixture.newID))
        ], expectedGeneration: generation)
        let new = try #require(imported.first)
        try fixture.sql.execute("PRAGMA query_only = ON")
        let changes = fixture.sql.totalChanges

        browser.togglePreview(fixture.newID, inHistory: false, presented: oldRevision)
        try await wait("stale metadata body rejected") { browser.bodyStatus == .unavailable }
        #expect(browser.bodies.isEmpty)
        browser.navigatePage(forward: true, presented: oldRevision)
        try await wait("stale catalog cursor rejected") { browser.pageStatus == .unavailable }
        #expect(browser.page == nil)
        browser.search()
        try await wait("new catalog revision") { browser.pageStatus == .ready }
        let current = try #require(browser.page)
        #expect(current.catalogRevision != oldPage.catalogRevision)
        #expect(current.hits.first?.editionID == new.editionID)
        browser.togglePreview(fixture.newID, inHistory: false, presented: oldRevision)
        #expect(browser.bodies.isEmpty && browser.previewIDs.isEmpty)
        #expect(fixture.sql.totalChanges == changes)
    }

    @Test("The actual Skills settings default lays out metadata without body reads, then explicitly opens one body",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_INDEXED_SKILL_CATALOG"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
    func mountedReference() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try seed()
        let browser = SkillCatalogIndexBrowser(database: fixture.db)
        let capture = PresentationCapture()
        let status = sqlite3_set_authorizer(fixture.sql.handle, { _, action, table, column, _, _ in
            if action == SQLITE_READ, let table, let column, String(cString: table) == "versioned_skill_body",
               String(cString: column) == "markdown_utf8" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(fixture.sql.handle, nil, nil) }
        let view = ScrollView {
            SkillsSettingsView(browser: browser,
                fixture: .init(language: .english,
                    palette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray,
                                   surface: .white, border: .gray),
                    presented: { id, isBody, size in capture.observe(id, isBody: isBody, size: size) },
                    previewControl: { id, revision, history, action in
                        capture.actions[.init(id: id, revision: revision, history: history)] = action
                    }))
            .frame(width: 720)
        }
        let window = try mount(view)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        let changes = fixture.sql.totalChanges
        try await wait("actual metadata layout", window: window) {
            browser.page != nil && (capture.metadata[fixture.newID]?.height ?? 0) > 0
                && capture.actions[.init(id: fixture.newID, revision: browser.pageRevision, history: false)] != nil
        }
        #expect(capture.bodies.isEmpty && browser.bodies.isEmpty)
        #expect(try fixture.sql.scalar("PRAGMA query_only") as? Int64 == 1)
        try #require(sqlite3_set_authorizer(fixture.sql.handle, nil, nil) == SQLITE_OK)
        let revision = browser.pageRevision
        let action = try #require(capture.actions[.init(id: fixture.newID, revision: revision, history: false)])
        action.trigger()
        try await wait("actual explicit body layout", window: window) {
            (capture.bodies[fixture.newID]?.height ?? 0) > 0 && browser.bodyStatus == .ready
        }
        #expect(browser.bodies.map(\.markdown) == [fixture.newText])
        browser.edit(\.category, to: "research")
        action.trigger()
        browser.search()
        try await wait("new empty filtered page", window: window) { browser.pageStatus == .ready }
        #expect(browser.page?.hits.isEmpty == true && browser.bodies.isEmpty)
        #expect(fixture.sql.totalChanges == changes)
    }

    @Test("Actual current-card Hide and Restore controls are reversible and reject old button closures",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_INDEXED_SKILL_CATALOG"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
    func mountedShelfControls() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try seed()
        try fixture.sql.execute("PRAGMA query_only=OFF")
        let browser = SkillCatalogIndexBrowser(database: fixture.db)
        let capture = PresentationCapture()
        let view = ScrollView {
            SkillsSettingsView(browser: browser,
                fixture: .init(language: .english,
                    palette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray,
                                   surface: .white, border: .gray),
                    presented: { id, isBody, size in capture.observe(id, isBody: isBody, size: size) },
                    previewControl: { _, _, _, _ in },
                    shelfControl: { id, revision, hide, action in
                        capture.shelfActions[.init(id: id, revision: revision, history: hide)] = action
                    }))
            .frame(width: 720)
        }
        let window = try mount(view)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try await wait("first visible shelf", window: window) {
            browser.page != nil
                && capture.shelfActions[.init(id: fixture.newID, revision: browser.pageRevision, history: true)] != nil
        }
        let original = browser.pageRevision
        let removed = try #require(capture.shelfActions[.init(id: fixture.newID, revision: original, history: true)])
        removed.trigger()
        try await wait("hide admitted and refreshed", window: window) {
            browser.pageStatus == .ready && browser.page?.hits.contains(where: { $0.editionID == fixture.newID }) == false
        }
        #expect(browser.bodies.isEmpty && !browser.shelfWriteFailed)
        let changes = fixture.sql.totalChanges
        removed.trigger()
        #expect(!browser.shelfUpdating)
        #expect(fixture.sql.totalChanges == changes)
        browser.selectShelf(.hidden)
        try await wait("restore button on actual hidden card", window: window) {
            browser.page?.hits.map(\.editionID) == [fixture.newID]
                && capture.shelfActions[.init(id: fixture.newID, revision: browser.pageRevision, history: false)] != nil
        }
        try #require(capture.shelfActions[.init(id: fixture.newID, revision: browser.pageRevision, history: false)]).trigger()
        try await wait("restore admitted and refreshed", window: window) {
            browser.pageStatus == .ready && browser.page?.hits.isEmpty == true
        }
        #expect(!browser.shelfWriteFailed)
        browser.selectShelf(.visible)
        try await wait("restored visible card", window: window) {
            browser.page?.hits.first?.editionID == fixture.newID
        }
        #expect(browser.bodies.isEmpty)
    }

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let guide: String
        let oldID: Int64
        let newID: Int64
        let oldText: String
        let newText: String
    }

    /// - Input: no profile, files or external sources.
    /// - Output: isolated synthetic immutable editions with a real current-head index.
    /// - What: only the fixture importer writes; all subsequent browser operations are query-only.
    /// - Dependencies: versioned skill import and in-memory SQLite.
    private func seed() throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let guide = "guide-25"
        let oldText = body(guide, version: "1.0"), newText = body(guide, version: "2.0")
        let proposals = (0..<26).map { index in
            proposal("guide-\(index)", version: "1.0", summary: "Synthetic indexed reference",
                     head: .ifAbsent)
        }
        let inserted = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
        let old = try #require(inserted.last)
        let changed = try db.importReviewedSkillEditions([
            proposal(guide, version: "2.0", summary: "Synthetic uniquesample reference",
                     head: .replace(expectedEditionID: old.editionID))
        ], expectedGeneration: generation)
        let new = try #require(changed.first)
        try sql.execute("PRAGMA query_only = ON")
        return .init(db: db, sql: sql, guide: guide, oldID: old.editionID, newID: new.editionID,
                     oldText: oldText, newText: newText)
    }

    private func body(_ guide: String, version: String) -> String {
        "# Fixture \(guide) \(version)\n\nLiteral synthetic text, no executable content."
    }

    private func proposal(_ guide: String, version: String, summary: String,
                          head: VersionedSkillImportHead) -> VersionedSkillImportEdition {
        let bytes = Data(body(guide, version: version).utf8)
        return .init(guideID: guide, versionLabel: version, sourceOrigin: "local",
            sourceLocator: "local:" + guide, sourceRevision: "rev-" + version,
            licenseID: "CC0-1.0", licenseNotice: "Synthetic CC0-1.0 fixture",
            authorDeclared: "Fixture author", name: "Synthetic " + guide, summary: summary,
            category: "development", tags: ["test"], stack: ["swift"], declaredRequirements: [],
            content: .reviewedBody(markdownUTF8: bytes,
                                   expectedSHA256: VersionedSkillCatalogIdentity.digest(bytes)), head: head)
    }

    private struct PreviewKey: Hashable {
        let id: Int64
        let revision: UUID
        let history: Bool
    }

    @MainActor private final class PresentationCapture {
        var actions: [PreviewKey: PrimitiveButtonStyleConfiguration] = [:]
        var shelfActions: [PreviewKey: PrimitiveButtonStyleConfiguration] = [:]
        var metadata: [Int64: CGSize] = [:]
        var bodies: [Int64: CGSize] = [:]
        func observe(_ id: Int64, isBody: Bool, size: CGSize) {
            if isBody { bodies[id] = size } else { metadata[id] = size }
        }
    }

    @MainActor private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func mount<V: View>(_ view: V) throws -> NSWindow {
        let x = (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 20_000
        let y = (NSScreen.screens.map(\.frame.minY).min() ?? 0) - 20_000
        let frame = NSRect(x: x, y: y, width: 760, height: 1180)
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
        guard NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            window.contentView = nil
            window.close()
            throw FixtureError.visible
        }
        window.orderBack(nil)
        guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
              NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            throw FixtureError.visible
        }
        return window
    }

    private enum FixtureError: Error { case visible }

    /// - Input: exact phase and asynchronous browser/native state predicate.
    /// - Output: bounded observation or a labelled failure.
    /// - What: only lays out the test's private window; no screen control calls.
    /// - Dependencies: the main actor and fixture lifecycle.
    private func wait(_ phase: String, window: NSWindow? = nil, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            window?.contentView?.layoutSubtreeIfNeeded()
            window?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if ready() { return }
        } while ContinuousClock.now < deadline
        try #require(ready(), "Indexed reference stage: \(phase)")
    }
}
