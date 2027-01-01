import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("Expected tasks: exact saved route")
struct ExpectedTaskOwnerRouteTests {
    private let chat = "original-chat"
    private let root = "/synthetic/owned"
    private let provider = "provider-A"
    private let model = "model-A"

    private func setup() throws -> (DatabaseManager, OrdinaryStoredHistoryScope, ExpectedTask) {
        let db = DatabaseManager.createInMemory()
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root,
                             modelId: model, providerId: provider)
        let task = ExpectedTask(sessionID: chat, text: "Examine café", status: .assessing)
        try db.insertExpectedTask(task)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root,
            expectedGeneration: generation)
        return (db, scope, task)
    }

    @Test("Only the exact task, owner, status and saved route are admitted")
    func exactTaskRoute() throws {
        let (db, scope, task) = try setup()
        let expected = ExpectedTaskOwnerRoute(providerID: provider, modelID: model)
        let route = try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .assessing)
        #expect(route == expected)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: UUID(),
            authoredText: task.text, status: .assessing) == nil)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: "Examine cafe\u{0301}", status: .assessing) == nil)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .deferred) == nil)
        try db.insertSession(id: "foreign", projectId: root, title: "Other", directory: root,
                             modelId: "other-model", providerId: "other-provider")
        let foreign = try db.readOrdinaryHistoryScope(sessionID: "foreign", expectedDirectory: root,
            expectedGeneration: scope.storage.generation)
        #expect(try db.expectedTaskOwnerRoute(scope: foreign, taskID: task.id,
            authoredText: task.text, status: .assessing) == nil)
    }

    @Test("Legitimate state progression reuses only the saved route; cancel and route change retire stale evidence")
    func changedRouteAndCancellation() throws {
        let (db, scope, task) = try setup()
        let prior = try #require(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .assessing))
        var state = task
        try #require(ExpectedTaskStatusLogic.transition(&state, to: .deferred))
        try db.updateExpectedTask(state)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .deferred) == prior)
        _ = try db.updateSessionModel(sessionId: chat, modelId: "different", providerId: provider)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .deferred) != prior)
        try #require(ExpectedTaskStatusLogic.transition(&state, to: .cancelled))
        try db.updateExpectedTask(state)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .deferred) == nil)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .cancelled) == nil)
    }

    @Test("An archived chat or removed owner row cannot supply a stale route")
    func archivedOrMissingOwner() throws {
        let (db, scope, task) = try setup()
        try db.archiveSession(id: chat)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .assessing) == nil)
        _ = try db.deleteSession(id: chat)
        #expect(try db.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
            authoredText: task.text, status: .assessing) == nil)
    }
}
