import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@MainActor
@Suite("Exact terminal quality review owner")
struct CompletedQualityReviewGuardTests {
    @Test("Background A keeps its saved orchestrator mode while visible B changes; B cannot borrow the receipt")
    func savedModeIndependentOfVisibleChat() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let project = "synthetic-project"
        let directory = "/synthetic/quality-mode"
        let a = "review-é"
        let b = "visible-b"
        try db.insertProject(id: project, name: "Synthetic", path: directory)
        for id in [a, b] {
            try db.insertSession(id: id, projectId: project, title: "Synthetic", directory: directory)
        }
        try db.setSessionContextMode(sessionId: a, modeRaw: ContextMode.orchestrator.rawValue)
        try db.setSessionContextMode(sessionId: b, modeRaw: ContextMode.normal.rawValue)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: a, expectedDirectory: directory,
                                                    expectedGeneration: generation)
        let receipt = try #require(CompletedQualityReviewGuard.ContextModeReceipt.capture(scope: scope, database: db,
            actualMode: .orchestrator, inheritedMode: .normal, hasInternalModel: true))
        #expect(receipt.remainsCurrent(sessionID: a, database: db, hasInternalModel: true))
        #expect(!receipt.remainsCurrent(sessionID: b, database: db, hasInternalModel: true))
        #expect(!receipt.remainsCurrent(sessionID: "review-e\u{301}", database: db, hasInternalModel: true))
        #expect(!receipt.canContinueFromSelectedChat(selectedSessionID: b, visibleSessionID: b))
        #expect(receipt.canContinueFromSelectedChat(selectedSessionID: a, visibleSessionID: a))
        #expect(!receipt.canContinueFromSelectedChat(selectedSessionID: a, visibleSessionID: b))
        try db.setSessionContextMode(sessionId: b, modeRaw: ContextMode.pointContext.rawValue)
        #expect(receipt.remainsCurrent(sessionID: a, database: db, hasInternalModel: true))
        #expect(!receipt.remainsCurrent(sessionID: a, database: db, hasInternalModel: false))
        try db.setSessionContextMode(sessionId: a, modeRaw: ContextMode.normal.rawValue)
        #expect(!receipt.remainsCurrent(sessionID: a, database: db, hasInternalModel: true))
        #expect(db.localCommandStorageStamp(expectedGeneration: generation) == scope.storage)
    }

    @Test("Inherited mode is frozen at the original send; explicit mode change or storage replacement is denied")
    func inheritedModeAndStorageDenial() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let id = "legacy-review"
        try db.insertSession(id: id, projectId: ChatSession.standaloneProjectKey, title: "Synthetic", directory: "")
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: id, expectedDirectory: "", expectedGeneration: generation)
        #expect(try db.readOrdinaryHistoryContextMode(owner: scope.owner, expectedStorage: scope.storage) == nil)
        let receipt = try #require(CompletedQualityReviewGuard.ContextModeReceipt.capture(scope: scope, database: db,
            actualMode: .pointContext, inheritedMode: .pointContext, hasInternalModel: true))
        #expect(receipt.remainsCurrent(sessionID: id, database: db, hasInternalModel: true))
        #expect(CompletedQualityReviewGuard.ContextModeReceipt.capture(scope: scope, database: db,
            actualMode: .normal, inheritedMode: .pointContext, hasInternalModel: true) == nil)
        try db.setSessionContextMode(sessionId: id, modeRaw: ContextMode.pointContext.rawValue)
        #expect(!receipt.remainsCurrent(sessionID: id, database: db, hasInternalModel: true))
        try db.setSessionContextMode(sessionId: id, modeRaw: "invalid")
        #expect(CompletedQualityReviewGuard.ContextModeReceipt.capture(scope: scope, database: db,
            actualMode: .normal, inheritedMode: .normal, hasInternalModel: true) == nil)
        let foreignDB = DatabaseManager.createInMemory()
        #expect(!receipt.remainsCurrent(sessionID: id, database: foreignDB, hasInternalModel: true))
    }

    @Test("Exact successful callback is reviewable; newer failure or same-row replacement cannot review old work")
    func exactTerminalNonce() throws {
        let center = TurnPhaseCenter()
        let chat = "quality-fixture"
        let completed = center.begin(sessionID: chat, assistantID: "assistant")
        try #require(center.move(to: .requesting, for: completed))
        try #require(center.move(to: .finished, for: completed))
        let answer = Message(id: "assistant", role: .assistant, content: "actual answer", isFinished: true)
        let old = Message(id: "older", role: .assistant, content: "older success", isFinished: true)
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: completed,
            phases: center, messages: [old, answer])?.id == "assistant")
        let next = Message(id: "newer", role: .assistant, content: "", isStreaming: true)
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: completed,
            phases: center, messages: [old, answer, next]) == nil)
        // Queued/new human admission may write the row before a new phase is assigned.
        let newerHuman = Message(id: "new-human", role: .user, content: "new request")
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: completed,
            phases: center, messages: [old, answer, newerHuman]) == nil)
        let sameRow = center.begin(sessionID: chat, assistantID: "assistant")
        try #require(center.move(to: .requesting, for: sameRow))
        try #require(center.move(to: .finished, for: sameRow))
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: completed,
            phases: center, messages: [old, answer]) == nil)
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: sameRow,
            phases: center, messages: [old, answer])?.id == "assistant")
    }

    @Test("Wrong bytewise owner, partial row and a failed terminal phase are not reviewable")
    func partialAndFailedDenied() throws {
        let center = TurnPhaseCenter()
        let chat = "chat-é"
        let turn = center.begin(sessionID: chat, assistantID: "answer-é")
        try #require(center.move(to: .requesting, for: turn))
        try #require(center.move(to: .finished, for: turn))
        let answer = Message(id: "answer-é", role: .assistant, content: "fixture", isFinished: true)
        let alias = Message(id: "answer-e\u{301}", role: .assistant, content: "fixture", isFinished: true)
        let partial = Message(id: "answer-é", role: .assistant, content: "partial", isFinished: true,
                              wasInterrupted: true)
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: "chat-e\u{301}", completedTurn: turn,
            phases: center, messages: [answer]) == nil)
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: turn,
            phases: center, messages: [alias]) == nil)
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: turn,
            phases: center, messages: [partial]) == nil)
        let failed = center.begin(sessionID: chat, assistantID: "answer-é")
        try #require(center.move(to: .requesting, for: failed))
        try #require(center.move(to: .failed(reason: "fixture"), for: failed))
        #expect(CompletedQualityReviewGuard.latestAnswer(sessionID: chat, completedTurn: failed,
            phases: center, messages: [answer]) == nil)
    }
}
