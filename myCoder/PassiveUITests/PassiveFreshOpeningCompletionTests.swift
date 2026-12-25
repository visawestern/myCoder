import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
@testable import MyCoderUI

/// Production panel completion handoff only; no AppState, provider, profile,
/// active generation, or actual ordinary window interaction.
@MainActor
@Suite("Passive fresh local completion lifecycle")
struct PassiveFreshOpeningCompletionTests {
    private typealias Runtime = PassiveStructuralPanelRuntime
    private typealias Intent = PassiveFreshOpeningIntent
    private let root = "/synthetic/fresh-completion"

    @Test("Actual completion handoff accepts one exact same-read witness and any later source publication invalidates it")
    func completedSourceFence() throws {
        let fixture = try makeFixture()
        let runtime = Runtime()
        runtime.enter(fixture.scope)
        let accepted = runtime.acceptCompletedFreshRead(fixture.request, result: fixture.result)
        #expect(accepted)
        #expect(runtime.completedFreshRead != nil)
        #expect(runtime.lastCompletedFreshOpeningID == fixture.request.scope.openingID)
        let repeated = runtime.acceptCompletedFreshRead(fixture.request, result: fixture.result)
        #expect(!repeated)
        runtime.sourceChanged()
        #expect(runtime.completedFreshRead == nil)
        #expect(runtime.lastCompletedFreshOpeningID == fixture.request.scope.openingID)
        let reentry = runtime.acceptCompletedFreshRead(fixture.request, result: fixture.result)
        #expect(!reentry)
        #expect(runtime.completedFreshRead == nil)
        // No history was written or reloaded by the actual runtime handoff.
        let persisted = try fixture.bridge.db.getMessagesBySession(sessionId: fixture.scope.owner.chatID)
        #expect(persisted.map(\.id) == fixture.result.read.messages.map(\.id))
    }

    @Test("A previously published body, reader input and foreign owner each reject a cold completion")
    func firstPublicationAndOwnership() throws {
        let fixture = try makeFixture()
        let runtime = Runtime()
        runtime.enter(fixture.scope)
        runtime.noteFreshNonemptyPublication()
        let late = runtime.acceptCompletedFreshRead(fixture.request, result: fixture.result)
        #expect(!late)
        #expect(runtime.completedFreshRead == nil)

        let foreign = Runtime.Scope(
            owner: .init(windowID: fixture.scope.owner.windowID, chatID: fixture.scope.owner.chatID,
                         displayGeneration: UUID()),
            projectRoot: root, hydrationVisitID: UUID())
        runtime.enter(foreign)
        let wrongOwner = runtime.acceptCompletedFreshRead(fixture.request, result: fixture.result)
        #expect(!wrongOwner)
        #expect(runtime.completedFreshRead == nil)

        runtime.enter(fixture.scope)
        runtime.noteInteraction()
        let afterInput = runtime.acceptCompletedFreshRead(fixture.request, result: fixture.result)
        #expect(!afterInput)
        #expect(runtime.completedFreshRead == nil)
    }

    private struct Fixture {
        let scope: Runtime.Scope
        let request: Runtime.FreshReadRequest
        let result: PassiveLocalOpeningReadResult
        let bridge: DatabaseBridge
    }

    private func makeFixture() throws -> Fixture {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory)
        let chat = "synthetic-" + UUID().uuidString
        try database.insertProject(id: "synthetic", name: "Synthetic", path: root)
        try database.insertSession(id: chat, projectId: "synthetic", title: "Synthetic", directory: "")
        for index in 0..<12 {
            try database.insertMessage(id: "u\(index)", sessionId: chat, role: "user",
                                       content: "Question \(index)", isFinished: true)
            try database.insertMessage(id: "a\(index)", sessionId: chat, role: "assistant",
                                       content: "Answer \(index)", isFinished: true)
        }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: root))
        let read = bridge.loadPassiveOpeningTail(sessionId: chat, take: 60)
        try #require(read.witness != nil)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        let scope = Runtime.Scope(owner: owner, projectRoot: root, hydrationVisitID: UUID())
        let opening = Intent.Scope(owner: owner, projectRoot: root,
                                   hydrationVisitID: scope.hydrationVisitID, openingID: UUID())
        var intent = Intent()
        let began = intent.begin(scope: opening, previousVisitID: nil, conditions: .init(
            isLocal: true, hasCachedOrMergedRows: false, hasPublishedNonemptyBody: false,
            hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false))
        try #require(began)
        let request = Runtime.FreshReadRequest(intent: intent, scope: opening, bridge: bridge)
        let result = PassiveLocalOpeningReadResult(request: .init(sessionID: chat, openingID: opening.openingID,
            hydrationVisitID: opening.hydrationVisitID), read: read, totalMessageCount: 24)
        return Fixture(scope: scope, request: request, result: result, bridge: bridge)
    }
}
