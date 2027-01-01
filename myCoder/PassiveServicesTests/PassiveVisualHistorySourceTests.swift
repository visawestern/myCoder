import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@Suite("Passive visual history source exact scene and visit")
struct PassiveVisualHistorySourceTests {
    @Test("Real saved text parts take precedence, omitted complex data does not create full messages")
    func boundedSourcePresentation() throws {
        let (db, source, scope) = try fixture()
        let opening = try #require(try source.open(scope: scope))
        #expect(opening.interval.rowCount == 4 && opening.interval.userAnchors.count == 2)
        let page = try #require(try source.readPage(opening: opening, currentScope: scope,
                                                    direction: .older, rowLimit: 4))
        #expect(page.rows.map(\.messageID) == ["first", "answer", "second", "stopped"])
        let answer = try #require(page.rows.first { $0.messageID == "answer" })
        #expect(answer.visibleTexts == ["visible text", "second part"])
        #expect(answer.visibleText == "visible text\n\nsecond part")
        #expect(answer.needsMaterialization)
        #expect(answer.persistedIsFinished && !answer.persistedIsStreaming)
        let stopped = try #require(page.rows.first { $0.messageID == "stopped" })
        #expect(stopped.persistedWasInterrupted == nil && stopped.needsMaterialization)
        #expect(stopped.visibleText == "saved answer")
        let first = try #require(page.rows.first)
        #expect(first.role == .user && first.visibleText == "question")
        #expect(page.olderCursor == nil && page.newerCursor == nil)
        #expect(try source.isCurrent(opening: opening, currentScope: scope))
        // Synthetic write only: a ready page is no longer publishable.
        try db.insertMessage(id: "new", sessionId: scope.owner.chatID, role: "user", content: "new")
        #expect(!(try source.isCurrent(opening: opening, currentScope: scope)))
        #expect(try source.readPage(opening: opening, currentScope: scope, direction: .older) == nil)
    }

    @Test("Wrong scene, exact byte alias, scope revision and different source reject the opening")
    func staleAndForeignSceneReads() throws {
        let (db, source, scope) = try fixture()
        let opening = try #require(try source.open(scope: scope))
        let revised = PassiveVisualHistoryScope(owner: scope.owner, projectRoot: scope.projectRoot,
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: scope.hydrationVisitID, sourceRevision: UUID())
        let aliasOwner = ChatTurnDisplayPolicy.Owner(windowID: scope.owner.windowID,
            chatID: scope.owner.chatID.decomposedStringWithCanonicalMapping, displayGeneration: scope.owner.displayGeneration)
        try #require(aliasOwner.chatID == scope.owner.chatID && !aliasOwner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8))
        let alias = PassiveVisualHistoryScope(owner: aliasOwner, projectRoot: scope.projectRoot,
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: scope.hydrationVisitID,
            sourceRevision: scope.sourceRevision)
        for stale in [revised, alias] {
            #expect(!(try source.isCurrent(opening: opening, currentScope: stale)))
            #expect(try source.readPage(opening: opening, currentScope: stale, direction: .older) == nil)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: try OwnedPassiveFixtureDirectory.runnerRoot())
        let sameSceneOtherSource = PassiveVisualHistorySource(sceneID: source.sceneID, bridge: bridge)
        #expect(try sameSceneOtherSource.readPage(opening: opening, currentScope: scope, direction: .older) == nil)
        let foreign = PassiveVisualHistorySource(sceneID: UUID(), bridge: bridge)
        #expect(try foreign.open(scope: scope) == nil)
        let wrongDirectory = PassiveVisualHistoryScope(owner: scope.owner, projectRoot: scope.projectRoot,
            sessionDirectory: "/other", hydrationVisitID: scope.hydrationVisitID, sourceRevision: scope.sourceRevision)
        #expect(try source.open(scope: wrongDirectory) == nil)
        let wrongRoot = PassiveVisualHistoryScope(owner: scope.owner, projectRoot: "/other",
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: scope.hydrationVisitID,
            sourceRevision: scope.sourceRevision)
        #expect(try source.open(scope: wrongRoot) == nil)
        let aliasOpening = try #require(try source.open(scope: alias))
        let aliasPage = try #require(try source.readPage(opening: aliasOpening, currentScope: alias, direction: .older))
        #expect(aliasPage.rows.map(\.messageID) == ["alias-only"])
    }


    @Test("An explicitly opened saved row recovers only ordinary prose and keeps source/visit authority exact")
    func individualSavedProseRecovery() throws {
        let (db, source, scope) = try fixture()
        let prose = String(repeating: "a", count: 300_000)
        try db.insertMessage(id: "aggregate-omitted", sessionId: scope.owner.chatID, role: "assistant",
                             content: "fallback not displayed", metadata: "{\"wasInterrupted\":true}")
        try db.insertMessagePart(id: "aggregate-text", messageId: "aggregate-omitted", type: "text",
            content: "<system-reminder>not visible</system-reminder>\(prose)", sequenceOrder: 0)
        try db.insertMessagePart(id: "aggregate-image", messageId: "aggregate-omitted", type: "image",
            content: "synthetic omitted image", sequenceOrder: 1)
        try db.insertMessage(id: "latest", sessionId: scope.owner.chatID, role: "assistant", content: prose)
        let opening = try #require(try source.open(scope: scope))
        let page = try #require(try source.readPage(opening: opening, currentScope: scope, direction: .older))
        let omitted = try #require(page.rows.first { $0.messageID == "aggregate-omitted" })
        let admitted = try #require(page.rows.last)
        #expect(omitted.canReadVisibleTextIndividually && omitted.visibleTexts.isEmpty)
        #expect(admitted.visibleText == prose && !admitted.canReadVisibleTextIndividually)
        let result = try #require(try source.readRow(opening: opening, currentScope: scope, receipt: omitted.receipt))
        #expect(result.receipt == omitted.receipt && result.index == omitted.index)
        #expect(result.messageID.utf8.elementsEqual(omitted.messageID.utf8))
        #expect(result.visibleTexts == [prose] && result.visibleText == prose)
        #expect(result.persistedWasInterrupted == nil && result.needsMaterialization)
        #expect(!result.canReadVisibleTextIndividually)
        #expect(try source.isCurrent(opening: opening, currentScope: scope))
        #expect(try source.readRow(opening: opening, currentScope: scope, receipt: admitted.receipt) == nil)
        try rejectForeignIndividualRead(db, source: source, scope: scope, opening: opening, receipt: omitted.receipt)
        let unchanged = try #require(try source.readPage(opening: opening, currentScope: scope, direction: .older))
        #expect(unchanged.rows.map(\.receipt) == page.rows.map(\.receipt))
        #expect(unchanged.rows.first { $0.receipt == omitted.receipt }?.visibleText == nil)
        try db.insertMessage(id: "subsequent", sessionId: scope.owner.chatID, role: "user", content: "new")
        #expect(try source.readRow(opening: opening, currentScope: scope, receipt: omitted.receipt) == nil)
        #expect(!(try source.isCurrent(opening: opening, currentScope: scope)))
    }

    private func rejectForeignIndividualRead(
        _ db: DatabaseManager, source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
        opening: PassiveVisualHistorySource.Opening, receipt: PassiveVisualHistoryRowReceipt
    ) throws {
        let revised = PassiveVisualHistoryScope(owner: scope.owner, projectRoot: scope.projectRoot,
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: UUID(), sourceRevision: scope.sourceRevision)
        #expect(try source.readRow(opening: opening, currentScope: revised, receipt: receipt) == nil)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: try OwnedPassiveFixtureDirectory.runnerRoot())
        let otherSource = PassiveVisualHistorySource(sceneID: source.sceneID, bridge: bridge)
        #expect(try otherSource.readRow(opening: opening, currentScope: scope, receipt: receipt) == nil)
        let aliasOwner = ChatTurnDisplayPolicy.Owner(windowID: scope.owner.windowID,
            chatID: scope.owner.chatID.decomposedStringWithCanonicalMapping, displayGeneration: scope.owner.displayGeneration)
        let alias = PassiveVisualHistoryScope(owner: aliasOwner, projectRoot: scope.projectRoot,
            sessionDirectory: scope.sessionDirectory, hydrationVisitID: scope.hydrationVisitID,
            sourceRevision: scope.sourceRevision)
        #expect(try source.readRow(opening: opening, currentScope: alias, receipt: receipt) == nil)
        let aliasOpening = try #require(try source.open(scope: alias))
        #expect(try source.readRow(opening: aliasOpening, currentScope: alias, receipt: receipt) == nil)
    }


    @Test("Real local adjacent navigation admits the exact prepared page only; wrong/stale pages do not mutate the feed")
    @MainActor
    func adjacentPreparedPageNavigation() async throws {
        let (db, store, source, scope) = try adjacentNavigationFixture()
        let initial = store.messages.map(\.id)
        let start = try #require(store.visibleWindowStart)
        let opening = try #require(try source.open(scope: scope))
        let adjacent = try #require(try source.readAdjacentPrefix(opening: opening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(store.messages), residentWindowStart: start))
        #expect(start == 51 && adjacent.receipt.rowCount == 40)
        let expectedPrefix = (10..<50).map { "reply-\($0)" }
        #expect(adjacent.page.rows.map(\.messageID) == expectedPrefix && store.messages.map(\.id) == initial)
        var hooks = 0, nativeCalls = 0
        store.onWillPrependOlder = { hooks += 1 }
        var wrongChecked = false
        let wrong = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: adjacent.receipt.rowCount, authorizesPreparedPage: { prepared, raw, currentStart in
                wrongChecked = true
                let reordered = PreparedOlderPage(start: prepared.start, fresh: Array(prepared.fresh.reversed()),
                    hasMore: prepared.hasMore, olderUserMessageCount: prepared.olderUserMessageCount, renderedRows: [:])
                return (try? source.authorizesPreparedPage(opening: opening, currentScope: scope,
                    receipt: adjacent.receipt, currentResident: raw, prepared: reordered,
                    currentWindowStart: currentStart)) == true
            }, beforeVisiblePrepend: { nativeCalls += 1; return true })
        #expect(wrongChecked && !wrong && hooks == 0 && nativeCalls == 0 && store.visibleWindowStart == start)
        #expect(store.messages.map(\.id) == initial && !store.isPagingOlder)

        // Actual detached page returned, but an unrelated synthetic DB write
        // before its publication invalidates the original immutable epoch.
        var staleWrote = false
        let stale = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: adjacent.receipt.rowCount, authorizesPreparedPage: { prepared, raw, currentStart in
                do {
                    try db.insertMessage(id: "foreign-late", sessionId: "foreign", role: "assistant", content: "synthetic")
                    staleWrote = true
                    return try source.authorizesPreparedPage(opening: opening, currentScope: scope,
                        receipt: adjacent.receipt, currentResident: raw, prepared: prepared, currentWindowStart: currentStart)
                } catch {
                    Issue.record("Unexpected synthetic navigation test error: \(error)")
                    return false
                }
            }, beforeVisiblePrepend: { nativeCalls += 1; return true })
        #expect(staleWrote && !stale && hooks == 0 && nativeCalls == 0 && store.visibleWindowStart == start)
        #expect(store.messages.map(\.id) == initial && !store.isPagingOlder)

        let freshOpening = try #require(try source.open(scope: scope))
        let fresh = try #require(try source.readAdjacentPrefix(opening: freshOpening, currentScope: scope,
            residentSuffix: PassiveVisualHistorySource.residentKeys(store.messages), residentWindowStart: start))
        try await rejectNativeReservation(store: store, source: source, scope: scope, opening: freshOpening,
                                          adjacent: fresh, initialIDs: initial, start: start)
        #expect(hooks == 0)
        let added = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: fresh.receipt.rowCount, authorizesPreparedPage: { prepared, raw, currentStart in
                (try? source.authorizesPreparedPage(opening: freshOpening, currentScope: scope,
                    receipt: fresh.receipt, currentResident: raw, prepared: prepared,
                    currentWindowStart: currentStart)) == true
            }, beforeVisiblePrepend: { nativeCalls += 1; return true })
        #expect(added && hooks == 0 && nativeCalls == 1 && store.visibleWindowStart == 11 && !store.isPagingOlder)
        #expect(store.messages.map(\.id) == expectedPrefix + initial)
        #expect(store.currentSessionID == scope.owner.chatID)
        #expect(try db.countMessages(sessionId: scope.owner.chatID) == 111)
    }

    @MainActor
    private func rejectNativeReservation(
        store: MessageStore, source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
        opening: PassiveVisualHistorySource.Opening, adjacent: PassiveVisualHistoryAdjacentPrefix,
        initialIDs: [String], start: Int
    ) async throws {
        var pageAuthorized = false, nativeCalls = 0
        let reject = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: adjacent.receipt.rowCount, authorizesPreparedPage: { prepared, raw, currentStart in
                pageAuthorized = (try? source.authorizesPreparedPage(opening: opening, currentScope: scope,
                    receipt: adjacent.receipt, currentResident: raw, prepared: prepared,
                    currentWindowStart: currentStart)) == true
                return pageAuthorized
            }, beforeVisiblePrepend: { nativeCalls += 1; return false })
        // A real prepared page was authorized, but the deliberately refusing
        // native reservation callback must prevent *all* canonical mutation.
        #expect(pageAuthorized && nativeCalls == 1 && !reject)
        #expect(store.messages.map(\.id) == initialIDs && store.visibleWindowStart == start && !store.isPagingOlder)

        var missingInvoked = false
        let missing = await store.loadOlderFromDatabaseInBackground(sessionId: scope.owner.chatID,
            pageSize: adjacent.receipt.rowCount, authorizesPreparedPage: { _, _, _ in
                missingInvoked = true
                return true
            })
        #expect(!missing && !missingInvoked)
        #expect(store.messages.map(\.id) == initialIDs && store.visibleWindowStart == start && !store.isPagingOlder)
        #expect(try source.isCurrent(opening: opening, currentScope: scope))
    }

    @MainActor
    private func adjacentNavigationFixture()
        throws -> (DatabaseManager, MessageStore, PassiveVisualHistorySource, PassiveVisualHistoryScope) {
        let db = DatabaseManager.createInMemory()
        let chat = "fixture-adjacent"
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        for session in [chat, "foreign"] {
            try db.insertSession(id: session, projectId: "fixture", title: "Synthetic", directory: "/fixture")
        }
        try db.insertMessage(id: "request", sessionId: chat, role: "user", content: "")
        for i in 0..<110 {
            try db.insertMessage(id: "reply-\(i)", sessionId: chat, role: "assistant", content: "",
                                 reasoning: "Synthetic reason", isFinished: true)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: try OwnedPassiveFixtureDirectory.runnerRoot())
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false), initialAppTheme: .dark)
        store.loadFromDatabase(sessionId: chat, limit: 60)
        store.loadedSessionID = chat
        store.isPinnedToBottom = false
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: "/fixture", sessionDirectory: "/fixture",
                                               hydrationVisitID: store.partsHydrationVisitID, sourceRevision: UUID())
        return (db, store, PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge), scope)
    }

    private func fixture() throws -> (DatabaseManager, PassiveVisualHistorySource, PassiveVisualHistoryScope) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let chat = "fixture-é"
        let alias = chat.decomposedStringWithCanonicalMapping
        try db.insertProject(id: "fixture", name: "Fixture", path: "/fixture")
        for id in [chat, alias] {
            try db.insertSession(id: id, projectId: "fixture", title: "synthetic", directory: "/fixture")
        }
        try db.insertMessage(id: "first", sessionId: chat, role: "user", content: "question")
        try db.insertMessage(id: "answer", sessionId: chat, role: "assistant", content: "fallback not displayed")
        try db.insertMessagePart(id: "p1", messageId: "answer", type: "text",
                                 content: "<system-reminder>not visible</system-reminder>visible text", sequenceOrder: 0)
        try db.insertMessagePart(id: "p2", messageId: "answer", type: "text", content: "second part", sequenceOrder: 1)
        try db.insertMessagePart(id: "p3", messageId: "answer", type: "image",
                                 content: "no image bytes requested", sequenceOrder: 2)
        try db.insertMessage(id: "second", sessionId: chat, role: "user", content: "another request")
        try db.insertMessage(id: "stopped", sessionId: chat, role: "assistant", content: "saved answer",
                             metadata: "{\"wasInterrupted\":true}", isFinished: true)
        try db.insertMessage(id: "alias-only", sessionId: alias, role: "user", content: "separate byte identity")
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: "/fixture", sessionDirectory: "/fixture",
                                               hydrationVisitID: UUID(), sourceRevision: UUID())
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: try OwnedPassiveFixtureDirectory.runnerRoot())
        return (db, PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge), scope)
    }
}
