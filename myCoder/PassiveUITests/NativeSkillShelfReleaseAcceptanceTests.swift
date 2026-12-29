import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import class SQLite.Connection
import SQLite3
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// R05.06: actual localized shelf view, bounded metadata and tab lifetime.
@MainActor
@Suite("Release skill-library locale and scale", .serialized, .timeLimit(.minutes(1)))
struct NativeSkillShelfReleaseAcceptanceTests {
    @Test("Every indexed-shelf and settings key has an explicit translation, not a fallback",
          arguments: AppLanguage.allCases)
    func localShelfLabels(_ language: AppLanguage) throws {
        let keys: [AppLocalizationKey] = [
            .settingsTabSkills, .settingsTabMCPServers, .locSkills, .locSearch, .locSearchSkills,
            .locRefreshCatalog, .locPickerTag, .locPanelCollapseSection,
            .locSkillCatalogCategory, .locSkillCatalogVersion, .locSkillCatalogSource,
            .locSkillCatalogDeclaredAuthor, .locSkillCatalogDeclaredRequirements,
            .locSkillCatalogNoneListed, .locSkillCatalogNotRecorded, .locSkillCatalogVerificationNotRecorded,
            .locSkillCatalogReferenceOnly, .locSkillCatalogReferenceDescription,
            .locSkillCatalogReferenceUnavailable, .locSkillCatalogNoMatches,
            .locSkillCatalogPreviousPage, .locSkillCatalogNextPage,
            .locSkillCatalogHistoryUnavailable, .locSkillCatalogCompareVersions
        ]
        let code = try #require(language.localeIdentifier.split(separator: "_").first).description
        var labels: [String] = []
        for key in keys {
            let direct = try #require(AppLocalization.translations[key.rawValue]?[code])
            #expect(!direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(direct != key.rawValue)
            #expect(AppLocalization.string(key, language: language) == direct)
            labels.append(direct)
        }
        let shelf = SkillShelfLabels.localized(language)
        let index = SkillCatalogIndexLabels.localized(language)
        let library = VersionedSkillLibraryLabels.localized(language)
        let manual = SkillCatalogManualReferenceLabels.localized(language)
        let notes = PersonalSkillNotesLabels.localized(language)
        labels += [shelf.visible, shelf.hidden, shelf.hide, shelf.restore, shelf.scope, shelf.unavailable]
        labels += [index.displayed, index.refine, index.sourceRevision, index.license, index.imported,
                   index.currentAtRead, index.otherEdition, index.preview, index.bodyUnavailable,
                   index.checksNotLoaded, index.recordedChecks, index.earlierChecks,
                   index.invalidChecks, index.editions, index.compareSelect]
        labels += [library.installed, library.library, library.currentVersion, library.reviewedSeed,
                   library.guides, library.editions, library.preparing, library.ready, library.partial,
                   library.batches, library.failedBatch, library.failed, library.inserted, library.existing,
                   library.reused, library.retry, library.referenceNotes, library.noteInserted,
                   library.noteExisting, library.notesPending, library.notesFailed]
        labels += [manual.guideID, manual.stack, manual.task, notes.title, notes.copy, notes.copied]
        labels += [PointCopy.latestCheck, .anyCheck, .checkPassed, .checkFailed, .inconclusiveCheck, .noCheck]
            .map { $0.localized(language) }
        #expect(labels.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(shelf.visible != shelf.hidden && shelf.hide != shelf.restore)
        #expect(index.currentAtRead != index.otherEdition && index.bodyUnavailable != index.checksNotLoaded)
        #expect(library.library != library.installed)
        if language == .english {
            #expect(labels.allSatisfy { text in
                !text.unicodeScalars.contains { (0x0400...0x052F).contains(Int($0.value)) }
            })
        } else {
            #expect(shelf.scope != SkillShelfLabels.localized(.english).scope)
            #expect(index.bodyUnavailable != SkillCatalogIndexLabels.localized(.english).bodyUnavailable)
            #expect(library.library != VersionedSkillLibraryLabels.localized(.english).library)
        }
        // An absent value and explicitly empty list must never share a label.
        let expected: (unknown: String, none: String)
        switch language {
        case .english: expected = ("Not recorded", "None listed")
        case .russian: expected = ("Не указано", "Не перечислены")
        case .spanish: expected = ("No registrado", "Ninguno enumerado")
        case .french: expected = ("Non renseigné", "Aucun indiqué")
        case .german: expected = ("Nicht angegeben", "Keine aufgeführt")
        case .chineseSimplified: expected = ("未记录", "未列出任何要求")
        case .japanese: expected = ("記載なし", "列挙なし")
        case .korean: expected = ("기록 없음", "나열된 항목 없음")
        case .portuguese: expected = ("Não registado", "Nenhum listado")
        case .arabic: expected = ("غير مسجل", "لا توجد متطلبات مدرجة")
        }
        #expect(AppLocalization.string(.locSkillCatalogNotRecorded, language: language) == expected.unknown)
        #expect(AppLocalization.string(.locSkillCatalogNoneListed, language: language) == expected.none)
        #expect(expected.unknown != expected.none)
    }

    @Test("Real shelf mounts missing and empty metadata and empty filters in all ten display languages",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_INDEXED_SKILL_CATALOG"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"),
          arguments: AppLanguage.allCases)
    func mountedLocale(_ language: AppLanguage) async throws {
        try requireSyntheticHost()
        let seed = try makeSeed(count: 3, missingMetadata: true)
        try installMetadataOnlyAuthorizer(seed.sql)
        defer { _ = sqlite3_set_authorizer(seed.sql.handle, nil, nil) }
        let browser = SkillCatalogIndexBrowser(database: seed.db)
        let capture = Capture()
        let tabs = Tabs()
        let window = try mount(root(browser, capture, tabs, language: language))
        defer { close(window) }
        let changes = seed.sql.totalChanges
        try await wait("metadata geometry in \(language.rawValue)", window) {
            browser.pageStatus == .ready && capture.hasMetadata(seed.ids[2])
        }
        let page = try #require(browser.page)
        #expect(page.hits.count == 3)
        let missing = try #require(page.hits.first { $0.editionID == seed.ids[2] })
        let empty = try #require(page.hits.first { $0.editionID == seed.ids[1] })
        #expect(missing.bodySHA256 == nil && missing.licenseID == nil && missing.authorDeclared == nil)
        #expect(missing.stack == nil && missing.declaredRequirements == nil)
        #expect(empty.stack == [] && empty.declaredRequirements == [])
        #expect(browser.bodies.isEmpty && capture.bodies.isEmpty)
        browser.edit(\.text, to: "nothingmatchesmysyntheticfixture")
        browser.search()
        try await wait("empty filtered page in \(language.rawValue)", window) {
            browser.pageStatus == .ready && browser.page?.hits.isEmpty == true
        }
        #expect(browser.bodies.isEmpty && browser.previewIDs.isEmpty)
        #expect(seed.sql.totalChanges == changes)
        #expect(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow)
    }

    @Test("241 real SQLite heads paginate without body reads and tab dismissal revokes the old actual button",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_INDEXED_SKILL_CATALOG"] == "1"
                     && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
    func largeMountedShelf() async throws {
        try requireSyntheticHost()
        let seed = try makeSeed(count: 241, missingMetadata: false)
        try installMetadataOnlyAuthorizer(seed.sql)
        defer { _ = sqlite3_set_authorizer(seed.sql.handle, nil, nil) }
        let changes = seed.sql.totalChanges
        let browser = SkillCatalogIndexBrowser(database: seed.db)
        let capture = Capture()
        let tabs = Tabs()
        let window = try mount(root(browser, capture, tabs, language: .english))
        defer { close(window) }
        let last = try #require(seed.ids.last)
        try await wait("first actual page and its preview control", window) {
            browser.pageStatus == .ready && capture.hasMetadata(last)
                && capture.actions[.init(id: last, revision: browser.pageRevision)] != nil
        }
        let first = try #require(browser.page)
        let firstRevision = browser.pageRevision
        let oldAction = try #require(capture.actions[.init(id: last, revision: firstRevision)])
        #expect(first.hits.count == 24 && first.nextCursor != nil)
        #expect(browser.bodies.isEmpty && browser.previewIDs.isEmpty)
        var found = first.hits.map(\.editionID)
        var page = first
        for index in 1...10 {
            try #require(page.nextCursor != nil)
            let oldRevision = browser.pageRevision
            browser.navigatePage(forward: true, presented: oldRevision)
            try await wait("bounded metadata page \(index + 1)", window) {
                browser.pageStatus == .ready && browser.pageRevision != oldRevision
            }
            page = try #require(browser.page)
            #expect(page.hits.count == (index == 10 ? 1 : 24))
            #expect(browser.bodies.isEmpty && browser.previewIDs.isEmpty)
            found += page.hits.map(\.editionID)
        }
        #expect(page.nextCursor == nil && !page.hasMore)
        try #require(found.count == seed.ids.count)
        #expect(found == Array(seed.ids.reversed()))
        #expect(Set(found).count == seed.ids.count)
        oldAction.trigger()
        #expect(browser.previewIDs.isEmpty && browser.bodies.isEmpty)
        browser.navigatePage(forward: false, presented: browser.pageRevision)
        try await wait("previous page is restored", window) {
            browser.pageStatus == .ready && browser.page?.hits.count == 24
        }
        #expect(browser.page?.hits.map(\.editionID) == Array(found[216..<240]))
        tabs.showSkills = false
        try await wait("real shelf disappears on settings tab change", window) { browser.pageStatus == .idle }
        #expect(browser.page == nil && browser.bodies.isEmpty && !browser.hasPreviousPage)
        oldAction.trigger()
        #expect(browser.previewIDs.isEmpty)
        capture.metadata.removeAll()
        tabs.showSkills = true
        try await wait("real shelf remounts first page with a fresh receipt", window) {
            browser.pageStatus == .ready && capture.hasMetadata(last)
                && browser.pageRevision != firstRevision
                && capture.actions[.init(id: last, revision: browser.pageRevision)] != nil
        }
        #expect(browser.page?.hits.map(\.editionID) == first.hits.map(\.editionID))
        oldAction.trigger()
        #expect(browser.previewIDs.isEmpty && browser.bodies.isEmpty)
        #expect(capture.bodies.isEmpty)
        #expect(seed.sql.totalChanges == changes)
        #expect(try seed.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @MainActor @Observable fileprivate final class Tabs { var showSkills = true }
    private struct PreviewKey: Hashable { let id: Int64; let revision: UUID }
    @MainActor private final class Capture {
        var metadata: [Int64: CGSize] = [:]
        var bodies: [Int64: CGSize] = [:]
        var actions: [PreviewKey: PrimitiveButtonStyleConfiguration] = [:]
        func hasMetadata(_ id: Int64) -> Bool {
            guard let size = metadata[id] else { return false }
            return size.width > 0 && size.height > 0
        }
    }

    private struct Root: View {
        let browser: SkillCatalogIndexBrowser
        let fixture: SkillCatalogIndexFixture
        let tabs: Tabs
        var body: some View {
            ScrollView {
                if tabs.showSkills { SkillsSettingsView(browser: browser, fixture: fixture).frame(width: 720) }
                else { Text(verbatim: "Synthetic other settings tab") }
            }
            .environment(\.locale, Locale(identifier: fixture.language.localeIdentifier))
            .environment(\.layoutDirection, fixture.language.isRTL ? .rightToLeft : .leftToRight)
            .environment(\.interfaceFontScale, 1)
        }
    }

    private func root(_ browser: SkillCatalogIndexBrowser, _ capture: Capture, _ tabs: Tabs,
                      language: AppLanguage) -> Root {
        .init(browser: browser, fixture: .init(language: language,
            palette: .init(textPrimary: .black, textSecondary: .gray, textMuted: .gray, surface: .white, border: .gray),
            presented: { id, body, size in
                if body { capture.bodies[id] = size } else { capture.metadata[id] = size }
            },
            previewControl: { id, revision, history, action in
                if !history { capture.actions[.init(id: id, revision: revision)] = action }
            }), tabs: tabs)
    }

    private struct Seed { let db: DatabaseManager; let sql: Connection; let ids: [Int64] }

    /// - Input: bounded synthetic records, no personal profile or external content.
    /// - Output: isolated in-memory SQLite with a genuine current-head index.
    /// - What: all later presentation operations run query-only.
    /// - Dependencies: reviewed-edition importer, prepared generation.
    private func makeSeed(count: Int, missingMetadata: Bool) throws -> Seed {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        var markers: [Int64] = []
        for start in stride(from: 0, to: count, by: 128) {
            let rows = (start..<min(start + 128, count)).map { index -> VersionedSkillImportEdition in
                let id = "r05-release-fixture-\(index)"
                let data = Data("# \(id)\n\nInert explicit synthetic guide.".utf8)
                let reference = missingMetadata && index == count - 1
                let explicitEmpty = missingMetadata && index == count - 2
                return .init(guideID: id, versionLabel: "fixture-1", sourceOrigin: "local",
                    sourceLocator: "local:" + id, sourceRevision: "fixture-revision",
                    licenseID: reference ? nil : "CC0-1.0", licenseNotice: reference ? nil : "Synthetic fixture license",
                    authorDeclared: reference ? nil : "Synthetic author", name: "Synthetic " + id,
                    summary: "Synthetic shelf reference", category: "development", tags: ["fixture"],
                    stack: reference ? nil : (explicitEmpty ? [] : ["Swift"]),
                    declaredRequirements: reference ? nil : (explicitEmpty ? [] : ["Swift 6"]),
                    content: reference ? .referenceOnly : .reviewedBody(markdownUTF8: data,
                        expectedSHA256: VersionedSkillCatalogIdentity.digest(data)), head: .ifAbsent)
            }
            let receipts = try db.importReviewedSkillEditions(rows, expectedGeneration: generation)
            #expect(receipts.count == rows.count && receipts.allSatisfy { $0.disposition == .inserted && $0.headChanged })
            markers += receipts.map(\.editionID)
        }
        try #require(markers.count == count)
        try sql.execute("PRAGMA query_only = ON")
        return .init(db: db, sql: sql, ids: markers)
    }

    private func installMetadataOnlyAuthorizer(_ sql: Connection) throws {
        let status = sqlite3_set_authorizer(sql.handle, { _, action, table, column, _, _ in
            guard action == SQLITE_READ, let table, let column else { return SQLITE_OK }
            let tableName = String(cString: table), field = String(cString: column)
            if tableName == "versioned_skill_body" && !["body_sha256", "byte_count"].contains(field) { return SQLITE_DENY }
            if ["sessions", "messages", "message_parts", "projects"].contains(tableName)
                || field == "license_notice" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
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

    private func mount(_ root: Root) throws -> NSWindow {
        let screens = NSScreen.screens
        let point = NSPoint(x: (screens.map(\.frame.minX).min() ?? 0) - 20_000,
                            y: (screens.map(\.frame.minY).min() ?? 0) - 20_000)
        let frame = NSRect(origin: point, size: NSSize(width: 760, height: 1180))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        guard screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            close(window); throw FixtureError.visible
        }
        window.orderBack(nil)
        guard window.alphaValue == 0, !window.isKeyWindow, !window.isMainWindow,
              screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else {
            close(window); throw FixtureError.visible
        }
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private enum FixtureError: Error { case visible }

    private func wait(_ phase: String, _ window: NSWindow, until ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if ready() { return }
        } while ContinuousClock.now < end
        try #require(ready(), "Skill shelf stage: \(phase)")
    }
}
