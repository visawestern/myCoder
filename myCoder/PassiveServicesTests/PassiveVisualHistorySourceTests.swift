import Foundation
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
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: FileManager.default.temporaryDirectory)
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
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: FileManager.default.temporaryDirectory)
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
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: FileManager.default.temporaryDirectory)
        return (db, PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge), scope)
    }
}
