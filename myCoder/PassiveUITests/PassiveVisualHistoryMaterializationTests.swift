import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
@testable import MyCoderUI

/// Tests the real bounded SQLite source and the actual browser's page-local
/// presentation state. No ordinary MessageStore, user profile or network.
@MainActor
@Suite("Bounded individual saved-history text", .serialized, .timeLimit(.minutes(1)))
struct PassiveVisualHistoryMaterializationTests {
    private static let firstID = "recovered-\u{00E9}"
    private static let secondID = "recovered-e\u{0301}"

    private struct Fixture {
        let database: DatabaseManager
        let request: PassiveVisualHistoryRequest
        let firstText: String
        let secondText: String
        let allIDs: [Data]
    }

    @Test("An explicit budget-omitted row fills its exact unchanged page slot and replaces the previous extra row")
    func oneIndependentTextRow() async throws {
        let fixture = try makeFixture()
        let state = PassiveVisualHistoryBrowserState()
        await state.open(fixture.request, isCurrent: { true })
        let page = try #require(state.page)
        let opening = try #require(state.opening)
        let first = try omittedRow(Self.firstID, in: page.rows)
        let second = try omittedRow(Self.secondID, in: page.rows)
        try #require(page.rows.count == 60 && page.olderCursor != nil)
        #expect(first.messageID == second.messageID)
        #expect(first.receipt != second.receipt)
        let pageID = state.pageID
        let originalIDs = page.rows.map { Data($0.messageID.utf8) }

        // A receipt for the same stored bytes but another opening is not
        // an authorized row of the actual currently displayed page.
        let source = fixture.request.source
        let scope = fixture.request.scope
        let opened = try source.open(scope: scope)
        let otherOpening = try #require(opened)
        let readPage = try source.readPage(opening: otherOpening, currentScope: scope,
                                           direction: .older, cursor: nil, rowLimit: 60)
        let otherPage = try #require(readPage)
        let foreign = try omittedRow(Self.firstID, in: otherPage.rows)
        #expect(foreign.receipt != first.receipt)
        await state.materialize(foreign.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.materializedRow == nil && state.failedMaterializationReceipt == nil)

        await state.materialize(first.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        try expectRecovered(first, expectedText: fixture.firstText, state: state)
        #expect(state.pageID == pageID && state.opening?.scope == opening.scope)
        #expect(state.displayRows.map { Data($0.messageID.utf8) } == originalIDs)
        let unchangedPage = try #require(state.page)
        let originalFirst = try omittedRow(Self.firstID, in: unchangedPage.rows)
        #expect(originalFirst.receipt == first.receipt)

        await state.materialize(second.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        try expectRecovered(second, expectedText: fixture.secondText, state: state)
        let previous = try omittedRow(Self.firstID, in: state.displayRows)
        #expect(previous.receipt == first.receipt)
        #expect(state.displayRows.map { Data($0.messageID.utf8) } == originalIDs)
        #expect(state.pageID == pageID)

        await state.navigate(older: true, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.pageID != pageID)
        #expect(state.materializedRow == nil && state.materializingReceipt == nil)
        #expect(state.failedMaterializationReceipt == nil)
        await state.navigate(older: false, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        let returnedPage = try #require(state.page)
        // The newer-direction budget may admit a different subset; only
        // the exact order and absence of independently retained rows matter.
        #expect(state.materializedRow == nil)
        #expect(state.displayRows.map(\.receipt) == returnedPage.rows.map(\.receipt))
        #expect(state.displayRows.map { Data($0.messageID.utf8) } == originalIDs)

        // Both controls retain the original mounted page ID even though
        // the current page again has the same cursor and a matching row receipt.
        let returnedPageID = state.pageID
        let returnedSecond = try omittedRow(Self.secondID, in: returnedPage.rows)
        try #require(second.receipt == returnedSecond.receipt && returnedPage.olderCursor != nil)
        #expect(returnedPageID != pageID)
        await state.materialize(second.receipt, presentedPageID: pageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.materializedRow == nil && state.failedMaterializationReceipt == nil)
        await state.navigate(older: true, presentedPageID: pageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.phase == .ready && state.pageID == returnedPageID)
        #expect(state.displayRows.map { Data($0.messageID.utf8) } == originalIDs)

        await state.materialize(returnedSecond.receipt, presentedPageID: returnedPageID,
                                request: fixture.request, isCurrent: { true })
        try expectRecovered(returnedSecond, expectedText: fixture.secondText, state: state)
        await state.navigate(older: true, presentedPageID: returnedPageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.pageID != returnedPageID && state.materializedRow == nil)

        let afterIDs = try fixture.database.getMessagesBySession(sessionId: scope.owner.chatID)
            .map { Data($0.id.utf8) }
        #expect(afterIDs == fixture.allIDs)
        state.cancel()
        #expect(state.page == nil && state.displayRows.isEmpty && state.materializedRow == nil)
    }

    @Test("A malformed individually bounded text read leaves the current page and previous successful row intact")
    func malformedRowKeepsPage() async throws {
        let fixture = try makeFixture(includeMalformed: true)
        let state = PassiveVisualHistoryBrowserState()
        await state.open(fixture.request, isCurrent: { true })
        let first = try omittedRow(Self.firstID, in: state.displayRows)
        let malformed = try omittedRow("malformed", in: state.displayRows)
        let pageID = state.pageID
        await state.materialize(first.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        try expectRecovered(first, expectedText: fixture.firstText, state: state)

        // The omitted body was not read at page-open time and cannot pass
        // strict UTF-8 validation on demand. The page stays current.
        await state.materialize(malformed.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: { true })
        #expect(state.phase == .ready && state.pageID == pageID)
        #expect(state.failedMaterializationReceipt == malformed.receipt)
        #expect(state.materializingReceipt == nil)
        try expectRecovered(first, expectedText: fixture.firstText, state: state)
        _ = try omittedRow("malformed", in: state.displayRows)
    }

    @Test("External write after individual read and A→B→A selection cannot publish a recovered row")
    func staleIndividualReadRejected() async throws {
        let fixture = try makeFixture()
        let sql = try #require(fixture.database.db)
        try sql.execute("PRAGMA query_only = OFF")
        let state = PassiveVisualHistoryBrowserState()
        await state.open(fixture.request, isCurrent: { true })
        let first = try omittedRow(Self.firstID, in: state.displayRows)
        var checks = 0
        var wrote = false
        await state.materialize(first.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: {
            checks += 1
            if checks == 2 {
                // Actual detached read has returned. Simulate an external
                // database change immediately before MainActor publication.
                do {
                    try fixture.database.insertMessage(id: "late-row", sessionId: fixture.request.scope.owner.chatID,
                                                       role: "assistant", content: "External saved text")
                    wrote = true
                } catch {
                    Issue.record("Synthetic external write failed: \(error)")
                }
            }
            return true
        })
        #expect(wrote && fixture.request.selectionIsCurrent())
        #expect(state.phase == .unavailable && state.page == nil && state.materializedRow == nil)

        await state.open(fixture.request, isCurrent: { true })
        let second = try omittedRow(Self.secondID, in: state.displayRows)
        checks = 0
        let scope = fixture.request.scope
        let foreign = PassiveVisualHistoryScope(
            owner: .init(windowID: scope.owner.windowID, chatID: "foreign", displayGeneration: UUID()),
            projectRoot: scope.projectRoot, sessionDirectory: scope.sessionDirectory,
            hydrationVisitID: UUID(), sourceRevision: UUID())
        await state.materialize(second.receipt, presentedPageID: state.pageID,
                                request: fixture.request, isCurrent: {
            checks += 1
            if checks == 2 {
                _ = fixture.request.holder.select(scope: foreign, sceneID: scope.owner.windowID,
                                                  bridge: fixture.request.bridge)
                _ = fixture.request.holder.select(scope: scope, sceneID: scope.owner.windowID,
                                                  bridge: fixture.request.bridge)
            }
            return true
        })
        #expect(!fixture.request.selectionIsCurrent())
        #expect(state.phase == .unavailable && state.page == nil && state.materializedRow == nil)
    }

    private func omittedRow(_ id: String, in rows: [PassiveVisualHistoryRow]) throws -> PassiveVisualHistoryRow {
        let row = try #require(rows.first { $0.messageID.utf8.elementsEqual(id.utf8) })
        try #require(row.canReadVisibleTextIndividually && row.visibleTexts.isEmpty)
        return row
    }

    private func expectRecovered(_ original: PassiveVisualHistoryRow, expectedText: String,
                                 state: PassiveVisualHistoryBrowserState) throws {
        let recovered = try #require(state.materializedRow)
        #expect(recovered.receipt == original.receipt && recovered.index == original.index)
        #expect(recovered.messageID.utf8.elementsEqual(original.messageID.utf8))
        #expect(!recovered.canReadVisibleTextIndividually)
        let exact = recovered.visibleText?.utf8.elementsEqual(expectedText.utf8) == true
        #expect(exact)
        let displayed = try #require(state.displayRows.first { $0.receipt == original.receipt })
        let displayedExact = displayed.visibleText?.utf8.elementsEqual(expectedText.utf8) == true
        #expect(displayedExact && state.materializingReceipt == nil)
    }

    private func makeFixture(includeMalformed: Bool = false) throws -> Fixture {
        let database = DatabaseManager.createInMemory()
        let sql = try #require(database.db)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-row-text-\(UUID())")
        let root = directory.path
        let chat = "synthetic-chat"
        try database.insertProject(id: "synthetic", name: "Synthetic", path: root)
        try database.insertSession(id: chat, projectId: "synthetic", title: "Saved", directory: root)
        try database.insertSession(id: "foreign", projectId: "synthetic", title: "Foreign", directory: root)
        try database.insertMessage(id: "request", sessionId: chat, role: "user", content: "Saved question")
        for index in 0..<65 {
            try database.insertMessage(id: "answer-\(index)", sessionId: chat, role: "assistant",
                                       content: "Saved answer \(index)", isFinished: true)
        }
        let firstText = String(repeating: "a", count: 260_000)
        let secondText = String(repeating: "b", count: 280_000)
        try database.insertMessage(id: Self.firstID, sessionId: chat, role: "assistant", content: firstText, isFinished: true)
        try database.insertMessage(id: Self.secondID, sessionId: chat, role: "assistant", content: secondText, isFinished: true)
        if includeMalformed {
            try database.insertMessage(id: "malformed", sessionId: chat, role: "assistant",
                                       content: String(repeating: "x", count: 270_000), isFinished: true)
        }
        try database.insertMessage(id: "latest", sessionId: chat, role: "assistant",
                                   content: String(repeating: "c", count: 300_000), isFinished: true)
        try sql.execute("UPDATE messages SET created_at = 42")
        let allIDs = try database.getMessagesBySession(sessionId: chat).map { Data($0.id.utf8) }
        if includeMalformed {
            try sql.execute("UPDATE messages SET content = CAST(X'FF' || zeroblob(270000) AS TEXT) WHERE id = 'malformed'")
        }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: directory)
        try sql.execute("PRAGMA query_only = ON")
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root, sessionDirectory: root,
                                             hydrationVisitID: UUID(), sourceRevision: UUID())
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: owner.windowID, bridge: bridge)
        let source = try #require(holder.source(sceneID: owner.windowID, bridge: bridge))
        let selection = try #require(holder.select(scope: scope, sceneID: owner.windowID, bridge: bridge))
        let request = PassiveVisualHistoryRequest(holder: holder, selection: selection, source: source,
                                                  bridge: bridge, language: .english)
        return Fixture(database: database, request: request, firstText: firstText,
                       secondText: secondText, allIDs: allIDs)
    }
}
