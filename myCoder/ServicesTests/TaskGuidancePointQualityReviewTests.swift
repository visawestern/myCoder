import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("G-A6 exact completed Point and Orchestrator quality review")
struct TaskGuidancePointQualityReviewTests {
    @MainActor private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let owner: OrdinaryStoredHistoryOwner
        let scope: TaskGuidanceOwnerReceipt.Scope
        let phases = TurnPhaseCenter()
        let turn: TurnPhaseCenter.Turn
        let receipt: PointDispatchedTaskGuidanceReviewReceipt
        let stored: TaskGuidancePointStoredObservation
        let expected: TaskGuidancePointExpected
        let answer = "Synthetic reviewed answer."
        let user: Message

        @MainActor init(mode: ContextMode) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let root = "/synthetic-point-review-" + UUID().uuidString
            let session = "chat-point-review"
            try db.insertProject(id: root, name: "Fixture", path: root)
            try db.insertSession(id: session, projectId: root, title: "Fixture", directory: root)
            let generation = try #require(db.startupReadReceipt)
            let saved = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
            let task = UUID()
            let identity = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
                feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity, sessionID: Data(session.utf8),
                projectRoot: Data(root.utf8), taskID: task)
            let route = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(
                baseURL: "https://point-review.invalid/v1", apiKey: nil, model: "fixture-model"),
                providerID: "fixture-provider", modelID: "fixture-model"))
            let scope = try #require(TaskGuidanceOwnerReceipt.Scope(owner: identity, backendProjectEpoch: UUID(),
                backendChatEpoch: 7, bridge: ObjectIdentifier(bridge), storedOwner: saved.owner, storage: saved.storage,
                contextMode: mode, agentMode: .build, route: route, stage: TaskGuidanceStageContext(), verifiedStack: nil))
            let prompt = "Brainstorm design ideas"
            let pending = try #require(TaskGuidanceOwnerReceipt.capture(scope: scope, origin: .human,
                userID: task.uuidString, prompt: prompt))
            var user = Message(id: task.uuidString, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
            try #require(bridge.saveMessageReportingFailure(user, sessionId: session))
            let first = try db.readTaskGuidanceLatestHuman(owner: saved.owner, expectedStorage: saved.storage,
                userID: user.id, rawAuthoredText: prompt)
            let authored = try #require(TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: scope, observation: first))
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build, taskOwner: identity)
            let date = Date(timeIntervalSince1970: 100)
            let snapshot = PointRequestSnapshot(requestID: "request-point", userID: user.id, assistantID: "assistant-point",
                mode: mode, recordedAt: date, sessionID: session, projectRoot: root, prompt: prompt,
                materials: [], sources: [], omitted: 0)
            let audit = "Synthetic compiled context: untrusted data, not a new human request."
            let summary = "Fixture context summary."
            var info = MessageSendInfo(modelID: "fixture-model", providerID: "fixture-provider", tools: [], sentAt: date)
            info.pointRequest = snapshot
            info.recordedContextCollection = .init(mode: mode, enteredPointCollection: true, observedAt: date)
            user.sendInfo = info
            user.contextSummary = summary
            user.parts += [.compiledContext(audit)]
            try #require(bridge.saveMessageReportingFailure(user, sessionId: session))
            try #require(bridge.saveMessageReportingFailure(Message(id: "assistant-point", role: .assistant,
                content: "", isStreaming: true), sessionId: session))
            let expected = TaskGuidancePointExpected(request: snapshot, rawPrompt: prompt, compiledContext: audit,
                contextSummary: summary, knownNotice: nil, assistantReport: nil)
            let stored = try db.readTaskGuidancePointStored(owner: saved.owner, expectedStorage: saved.storage, expected: expected)
            let turn = phases.begin(sessionID: session, assistantID: "assistant-point")
            #expect(PointDispatchedTaskGuidanceReviewReceipt(authored: authored, plan: plan, stored: stored,
                expected: expected, turn: turn, physicallyStarted: false) == nil)
            let receipt = try #require(PointDispatchedTaskGuidanceReviewReceipt(authored: authored, plan: plan,
                stored: stored, expected: expected, turn: turn, physicallyStarted: true))
            self.db = db
            self.bridge = bridge
            owner = saved.owner
            self.scope = scope
            self.turn = turn
            self.receipt = receipt
            self.stored = stored
            self.expected = expected
            self.user = user
        }

        @MainActor func current(_ visible: String? = nil) -> TaskGuidanceQualityReviewCapture? {
            receipt.completedCapture(bridge: bridge, turn: turn, phases: phases,
                visibleAnswer: visible ?? answer, planItems: [])
        }

        @MainActor func complete() throws {
            try #require(phases.move(to: .requesting, for: turn))
            let row = Message(id: "assistant-point", role: .assistant, content: answer,
                parts: [.toolCall(name: "read_file", args: "fixture.txt", result: "verified fixture", callID: "call"), .text(answer)],
                reasoning: "Fixture reasoning", isFinished: true)
            try #require(bridge.saveMessageReportingFailure(row, sessionId: owner.sessionID))
            #expect(current() == nil) // A saved body alone is not the successful completed attempt.
            try #require(phases.move(to: .finished, for: turn))
        }
    }

    @Test("Actual saved compiled request and completed point pair produce typed review only; no ordinary ledger",
          arguments: [ContextMode.pointContext, .orchestrator])
    func exactCompletedPair(mode: ContextMode) async throws {
        let f = try Fixture(mode: mode)
        #expect(f.current() == nil)
        try f.complete()
        let capture = try #require(f.current())
        #expect(capture.latestHumanPrompt == f.user.content && capture.answer == f.answer)
        #expect(capture.toolEvidence.contains("verified fixture"))
        #expect(capture.receipt.recommendation.recommendedProfile == .brainstorm)
        #expect(capture.acceptance.isEmpty && !f.receipt.mayUseProjectPlan)
        #expect(f.current("Wrong body") == nil)
        var calls = 0
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: capture, planItems: [],
            current: { f.current() }, noStopOrdered: true, reviewWithoutPlan: true, complete: { messages in
                calls += 1
                #expect(messages[0].content.contains("Captured review profile: brainstorm"))
                return #"{"score":30,"findings":[],"missing":["Offer distinct options"],"requiresUser":false,"reason":"Synthetic"}"#
            })
        #expect(calls == 1)
        guard case .hostReviewContinuation(let feedback)? = result?.decision else {
            Issue.record("Typed host feedback required, never fake-human continuation")
            return
        }
        #expect(feedback.origin == .automaticAssessment && feedback.receipt == capture.receipt)
        let persisted = try f.db.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.scope.storage,
            includeOrdinaryWireLedger: true)
        #expect(persisted.recordedTurns.isEmpty && persisted.entries.count == 2)
        try f.db.insertMessage(id: "next-human", sessionId: f.owner.sessionID, role: "user", content: "Next task")
        #expect(f.current() == nil)
    }

    @Test("Completed Point review rejects replacement of the physical compiled part even with identical body")
    func replacedCompiledPartIdentity() throws {
        let f = try Fixture(mode: .orchestrator)
        try f.complete()
        let captured = try #require(f.current())
        let connection = try #require(f.db.db)
        let observed = try connection.scalar("SELECT id FROM message_parts WHERE message_id=? COLLATE BINARY AND type='compiled_context'", f.user.id) as? String
        let original = try #require(observed)
        let replacement = "synthetic-replaced-compiled-part"
        try connection.run("UPDATE message_parts SET id=? WHERE id=? COLLATE BINARY", replacement, original)
        #expect(try connection.scalar("SELECT content FROM message_parts WHERE id=? COLLATE BINARY", replacement) as? String == f.expected.compiledContext)
        #expect(f.current() == nil)
        try connection.run("UPDATE message_parts SET id=? WHERE id=? COLLATE BINARY", original, replacement)
        #expect(f.current() == captured)
    }

    @Test("Completed Point review refuses excessive terminal tool bytes instead of treating truncation as evidence")
    func oversizedCompletedEvidence() throws {
        let f = try Fixture(mode: .orchestrator)
        try f.complete()
        let captured = try #require(f.current())
        let connection = try #require(f.db.db)
        try connection.run("UPDATE message_parts SET tool_result=? WHERE message_id='assistant-point' AND type='tool_call'",
            String(repeating: "x", count: 8_388_609))
        #expect(f.current() == nil)
        try connection.run("UPDATE message_parts SET tool_result='verified fixture' WHERE message_id='assistant-point' AND type='tool_call'")
        #expect(f.current() == captured)
    }

    @Test("Changed actual compiler receipt revokes an in-flight typed review even if restored")
    func changedPointReceiptRetiresReview() async throws {
        let f = try Fixture(mode: .orchestrator)
        try f.complete()
        let captured = try #require(f.current())
        var checks = 0, calls = 0
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: captured, planItems: [], current: {
                checks += 1
                if checks == 3 {
                    var changed = f.user
                    changed.parts = [.text(changed.content), .compiledContext("Changed compiler data")]
                    #expect(f.bridge.saveMessageReportingFailure(changed, sessionId: f.owner.sessionID))
                    let denied = f.current()
                    #expect(f.bridge.saveMessageReportingFailure(f.user, sessionId: f.owner.sessionID))
                    return denied
                }
                return f.current()
            }, noStopOrdered: true, reviewWithoutPlan: true, complete: { _ in
                calls += 1
                return #"{"score":30,"findings":[],"missing":["Synthetic finding"],"requiresUser":false,"reason":"Synthetic"}"#
            })
        #expect(calls == 1 && checks == 3 && result == nil)
        #expect(f.current() == captured) // Fresh evidence may agree; the retired review still does not publish.
    }
}
