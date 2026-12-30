import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Actual synthetic persisted human and shell, no UI or provider. This tests
/// the final helper before active host wiring and does not claim a visible send.
@MainActor
@Suite("G-A2 final owner-bound composition and ordinary prefix")
struct TaskGuidanceFinalCompositionTests {
    private typealias Gate = TaskGuidanceOwnerReceipt
    private typealias Final = TaskGuidanceFinalComposition
    private typealias Owner = TaskGuidanceProfileSelection.ContinuationOwner

    @MainActor
    private final class Fixture {
        let db = DatabaseManager.createInMemory()
        let bridge: DatabaseBridge
        let phases = TurnPhaseCenter()
        let stored = OrdinaryStoredHistoryOwner(sessionID: "synthetic-ga2-final",
            storedProjectID: ChatSession.standaloneProjectKey, storedDirectory: "")
        let stamp: LocalCommandStorageStamp
        let route: SendRoute = .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "model")
        let identity: Gate.RouteIdentity
        let scene = UUID()
        let sceneVisit = UUID()
        let feedVisit = UUID()
        let projectEpoch = UUID()
        let existing: TurnDelivery.Instruction
        let environment: TaskGuidanceSystemComposition.Environment

        struct Admitted {
            let raw: String
            let scope: Gate.Scope
            let authored: Gate.AuthoredObservation
            let plan: TaskGuidanceCardPlan.Plan
            let snapshot: OrdinaryStoredHistorySnapshot
            let phase: TurnPhaseCenter.Turn
        }

        init() throws {
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-ga2-final"))
            let generation = try #require(db.startupReadReceipt)
            stamp = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            try db.insertSession(id: stored.sessionID, projectId: stored.storedProjectID,
                                 title: "Synthetic GA2", directory: stored.storedDirectory)
            identity = try #require(Gate.RouteIdentity(route: route, providerID: "provider", modelID: "model"))
            let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis],
                instructions: ["LEGACY GENERIC TDD"], usesPlannerInstructions: false,
                source: .catalog, reason: "Synthetic tool contract", isGeneral: true,
                tools: [.readFile, .listDir, .writeFile, .runCommand])
            let contract = TurnToolContract(decision: decision, message: "Synthetic",
                route: route, agentMode: .build, profile: nil, size: .large,
                goal: false, all: false, plannerUnavailable: false, mcpTools: [])
            existing = .init(text: "LEGACY GENERIC TDD", decision: decision,
                blocks: [.init(title: "old", text: "LEGACY GENERIC TDD")], contract: contract)
            environment = .init(workingDirectory: nil, isGitRepository: false,
                capturedDate: Date(timeIntervalSince1970: 0), timeZone: try #require(TimeZone(secondsFromGMT: 0)))
        }

        /// - Input: synthetic actual text, unique task/row and assistant ID.
        /// - Output: real persisted provisional human/shell and live attempt.
        /// - What: follows actual bounded authored observation; no fabricated rows.
        /// - Dependencies: DatabaseBridge, TaskGuidanceOwnerReceipt, TurnPhaseCenter.
        func admit(_ prompt: String, store: MessageStore? = nil) throws -> Admitted {
            let taskID = UUID()
            let owner = Owner(sceneID: scene, sceneVisit: sceneVisit, feedVisit: feedVisit,
                databaseVisit: stamp.generation.guidanceVisitIdentity,
                sessionID: Data(stored.sessionID.utf8), projectRoot: nil, taskID: taskID)
            let scope = try #require(Gate.Scope(owner: owner, backendProjectEpoch: projectEpoch, backendChatEpoch: 7,
                bridge: ObjectIdentifier(bridge), storedOwner: stored, storage: stamp,
                contextMode: .normal, agentMode: .build, route: identity,
                stage: TaskGuidanceStageContext(), verifiedStack: nil))
            let row = taskID.uuidString
            let pending = try #require(Gate.capture(scope: scope, origin: .human, userID: row, prompt: prompt))
            let human = Message(id: row, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
            if let store { store.append(human, to: stored.sessionID) }
            else { try #require(bridge.saveMessageReportingFailure(human, sessionId: stored.sessionID)) }
            let observation = try db.readTaskGuidanceLatestHuman(owner: stored,
                expectedStorage: stamp, userID: row, rawAuthoredText: prompt)
            let authored = try #require(Gate.observePersistedHuman(pending, scope: scope, observation: observation))
            let assistant = "assistant-" + taskID.uuidString
            let phase = phases.begin(sessionID: stored.sessionID, assistantID: assistant)
            if let store { store.append(.init(id: assistant, role: .assistant, content: "", isStreaming: true), to: stored.sessionID) }
            else { try db.insertMessage(id: assistant, sessionId: stored.sessionID, role: "assistant", content: "", isFinished: false) }
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build, taskOwner: owner)
            let snapshot = try db.readOrdinaryStoredHistory(owner: stored, expectedStorage: stamp,
                                                              includeOrdinaryWireLedger: true)
            return .init(raw: prompt, scope: scope, authored: authored, plan: plan, snapshot: snapshot, phase: phase)
        }

        /// - Input: actual admitted synthetic turn and optional mismatched route/schema controls.
        /// - Output: final helper outcome.
        /// - What: exercise the production seam with same actual tool contract.
        /// - Dependencies: TaskGuidanceFinalComposition.
        func compose(_ a: Admitted, route: Gate.RouteIdentity? = nil, bridge foreign: DatabaseBridge? = nil,
                     schemas: [ToolSchema]? = nil, useWrongSchemas: Bool = false) -> Final.Outcome {
            let native = useWrongSchemas ? schemas : existing.contract.nativeTools(supported: true)
            return Final.bindAndCompose(authored: a.authored, plan: a.plan, latestHumanPrompt: a.raw,
                scope: a.scope, actualRoute: route ?? identity, bridge: foreign ?? bridge,
                snapshot: a.snapshot, turn: a.phase, phases: phases, existing: existing,
                actualNativeTools: native, toolInterface: .native, environment: environment,
                ownerRules: "Preserve user data.", interactionMode: .askWhenUncertain)
        }

        /// - Input: completed synthetic turn.
        /// - Output: a real saved answer and retired phase for next genuine human.
        /// - What: preserve chronology in the same owner and DB generation.
        /// - Dependencies: existing message writes and phase center.
        func complete(_ a: Admitted) throws {
            let assistant = try #require(a.phase.assistantID)
            try db.insertMessage(id: assistant, sessionId: stored.sessionID, role: "assistant",
                                 content: "Synthetic answer.", isFinished: true)
            try #require(phases.move(to: .requesting, for: a.phase))
            try #require(phases.move(to: .finished, for: a.phase))
        }
    }

    @Test("Final actual human and shell replace only instruction, not tools, nonce or ordinary message history")
    func readyConversation() throws {
        let f = try Fixture()
        let admitted = try f.admit("Hello!")
        let result = try #require(f.compose(admitted).prepared)
        #expect(result.bound.attemptID == admitted.phase.ordinaryWireAttemptID)
        #expect(result.instruction.decision == f.existing.decision)
        #expect(result.instruction.contract.names == f.existing.contract.names)
        #expect(result.guidance.recommendation.recommendedProfile == .conversation)
        #expect(result.guidance.selectedCards.isEmpty)
        #expect(!result.instruction.text.contains("TDD"))
        #expect(!result.instruction.text.contains("LEGACY GENERIC"))
        #expect(result.instruction.text.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(result.instruction.blocks.map(\.text).joined(separator: "\n\n") == result.instruction.text)
        #expect(result.advertisedNativeTools == f.existing.contract.nativeTools(supported: true))
        #expect(result.matchesRetained(scope: admitted.scope, actualRoute: f.identity,
            actualNativeTools: result.advertisedNativeTools, bridge: f.bridge, snapshot: admitted.snapshot,
            turn: admitted.phase, phases: f.phases))
        let stored = try f.db.readOrdinaryStoredHistory(owner: f.stored, expectedStorage: f.stamp,
                                                        includeOrdinaryWireLedger: true)
        #expect(stored.entries.map(\.record.content) == ["Hello!", ""])
        #expect(stored.recordedTurns.isEmpty)
    }

    @Test("Different original humans with unchanged actual system/schema keep exact ordinary prefix; changed advice does not")
    func ordinaryPrefixIsEvidenceNotAStaleProfile() throws {
        let f = try Fixture()
        let firstTurn = try f.admit("Hello!")
        let first = try #require(f.compose(firstTurn).prepared)
        try f.complete(firstTurn)
        let secondTurn = try f.admit("สวัสดีค่ะ")
        let second = try #require(f.compose(secondTurn).prepared)
        #expect(second.bound.attemptID != first.bound.attemptID)
        #expect(second.guidance.taskOwner.taskID != first.guidance.taskOwner.taskID)
        #expect(second.wirePrefix.matchesOrdinaryPrefix(first.wirePrefix))
        #expect(second.instruction.text == first.instruction.text)
        #expect(!first.matchesRetained(scope: secondTurn.scope, actualRoute: f.identity,
            actualNativeTools: first.advertisedNativeTools, bridge: f.bridge, snapshot: secondTurn.snapshot,
            turn: secondTurn.phase, phases: f.phases))
        try f.complete(secondTurn)
        let thirdTurn = try f.admit("Brainstorm options")
        let third = try #require(f.compose(thirdTurn).prepared)
        #expect(third.guidance.recommendation.recommendedProfile == .brainstorm)
        #expect(!third.wirePrefix.matchesOrdinaryPrefix(second.wirePrefix))
        #expect(!third.instruction.text.contains("TDD"))
        #expect(third.instruction.text != second.instruction.text)
        #expect(thirdTurn.snapshot.entries.map(\.record.content) ==
            ["Hello!", "Synthetic answer.", "สวัสดีค่ะ", "Synthetic answer.", "Brainstorm options", ""])
    }

    @Test("Actual H05 prepare projects the bound guidance into the ordinary encoded body without modifying history")
    func actualOrdinaryProjectionUsesFinalGuidance() async throws {
        let f = try Fixture()
        let earlier = try f.admit("Prior human.")
        try f.complete(earlier)
        let active = try f.admit("Hello!")
        let store = MessageStore(bridge: f.bridge, historyTurnPhases: f.phases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = f.stored.sessionID
        let schemas = f.existing.contract.nativeTools(supported: true)
        var observations = 0
        let prepared = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: active.scope.owner.taskID.uuidString, directory: f.stored.storedDirectory,
                  rawAuthoredText: active.raw, knownNotices: []),
            turn: active.phase, modelText: active.raw, directParts: [], system: f.existing.text,
            dialect: .native, bridge: f.bridge, store: store, phases: f.phases,
            resolveGuidance: { snapshot in
                observations += 1
                #expect(snapshot.entries.map(\.record.content) == ["Prior human.", "Synthetic answer.", "Hello!", ""])
                let result = Final.bindAndCompose(authored: active.authored, plan: active.plan,
                    latestHumanPrompt: active.raw, scope: active.scope, actualRoute: f.identity,
                    bridge: f.bridge, snapshot: snapshot, turn: active.phase, phases: f.phases,
                    existing: f.existing, actualNativeTools: schemas, toolInterface: .native,
                    environment: f.environment, ownerRules: "Preserve user data.", interactionMode: .askWhenUncertain)
                return try #require(result.prepared)
            })
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }
        #expect(observations == 1)
        let final = try #require(prepared.taskGuidance)
        #expect(final.guidance.recommendation.recommendedProfile == .conversation)
        #expect(prepared.systemPrompt == final.instruction.text)
        #expect(!prepared.systemPrompt.contains("TDD"))
        #expect(prepared.messages.map(\.role) == ["system", "user", "assistant", "user"])
        #expect(prepared.messages.map(\.content) == [prepared.systemPrompt, "Prior human.", "Synthetic answer.", "Hello!"])
        let body = DirectChatClient.requestBody(model: "model", messages: prepared.messages,
                                                stream: true, tools: final.advertisedNativeTools)
        let object = try #require(body.objectValue)
        let encoded = try #require(object["messages"])
        #expect(encoded == .array(prepared.messages.map { $0.openAIWireJSON() }))
        #expect(object["tools"] == schemas.map { .array($0.map(\.json)) })
        try prepared.admitDispatch(store: store, phases: f.phases)
        let stored = try f.db.readOrdinaryStoredHistory(owner: f.stored, expectedStorage: f.stamp,
                                                        includeOrdinaryWireLedger: true)
        #expect(stored.entries.map(\.record.content) == ["Prior human.", "Synthetic answer.", "Hello!", ""])
        #expect(stored.recordedTurns.isEmpty)
    }

    @Test("Dispatched guidance reobserves only a durably completed exact H05 attempt; typed follow-on stays nonhuman")
    func exactCompletedGuidanceReview() async throws {
        let f = try Fixture()
        let store = MessageStore(bridge: f.bridge, historyTurnPhases: f.phases, initialRenderAppearance: (.black, true))
        store.currentSessionID = f.stored.sessionID
        let a = try f.admit("Implement a Swift API", store: store)
        let prepared = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: a.scope.owner.taskID.uuidString, directory: f.stored.storedDirectory,
                rawAuthoredText: a.raw, knownNotices: []),
            turn: a.phase, modelText: a.raw, directParts: [], system: f.existing.text,
            dialect: .native, bridge: f.bridge, store: store, phases: f.phases,
            resolveGuidance: { _ in try #require(f.compose(a).prepared) })
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }
        let final = try #require(prepared.taskGuidance)
        let receipt = try #require(DispatchedTaskGuidanceReviewReceipt(final: final, plan: a.plan))
        let items = [PlanTodoItem(id: "T1", title: "API", status: "pending", todoStatus: "pending",
            dependsOn: [], acceptanceCriteria: ["Compile"], isActive: true)]
        let answer = "Synthetic API answer."
        func current(_ visible: String? = nil) -> TaskGuidanceQualityReviewCapture? {
            receipt.completedCapture(bridge: f.bridge, turn: a.phase, phases: f.phases,
                visibleAnswer: visible ?? answer, planItems: items)
        }
        #expect(current() == nil)
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: a.phase))
        try await prepared.capture.assistant(answer)
        try await prepared.capture.finish(.completed)
        #expect(current() == nil) // Durable wire outcome is not yet the finished saved body.
        try #require(store.deliverTerminalAssistantReply(for: a.phase, phases: f.phases, ordinaryTerminal: .completed,
            finish: { f.phases.move(to: .finished, for: $0) }, fill: { $0.content = answer }))
        let captured = try #require(current())
        #expect(captured.latestHumanPrompt == a.raw && captured.answer == answer)
        #expect(captured.receipt == final.guidance)
        #expect(current("Other visible answer") == nil)
        var dispatches = 0
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: captured, planItems: items,
            current: { current() }, noStopOrdered: true, complete: { messages in
                dispatches += 1
                #expect(messages[0].content.contains("Captured review profile:"))
                return "{\"score\":30,\"findings\":[],\"missing\":[\"Compile\"],\"requiresUser\":false,\"reason\":\"Fixture\"}"
            })
        #expect(dispatches == 1)
        guard case .hostReviewContinuation(let feedback)? = result?.decision else {
            Issue.record("Expected typed nonhuman assessment, not an automatic user row")
            return
        }
        #expect(feedback.origin == .automaticAssessment && feedback.receipt == final.guidance)
        let stored = try f.db.readOrdinaryStoredHistory(owner: f.stored, expectedStorage: f.stamp,
            includeOrdinaryWireLedger: true)
        #expect(stored.entries.map(\.record.content) == [a.raw, answer])
        try f.db.insertMessage(id: "new-human", sessionId: f.stored.sessionID, role: "user", content: "Next actual task")
        #expect(current() == nil)
    }

    @Test("Actual H05 preparation cannot fall back or bind when final guidance refuses")
    func actualOrdinaryProjectionRefusal() async throws {
        let f = try Fixture()
        let active = try f.admit("Hello!")
        let store = MessageStore(bridge: f.bridge, historyTurnPhases: f.phases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = f.stored.sessionID
        var observations = 0
        do {
            _ = try await OrdinaryDirectHistorySendService.prepare(
                .init(userID: active.scope.owner.taskID.uuidString, directory: f.stored.storedDirectory,
                      rawAuthoredText: active.raw, knownNotices: []),
                turn: active.phase, modelText: active.raw, directParts: [], system: f.existing.text,
                dialect: .native, bridge: f.bridge, store: store, phases: f.phases,
                resolveGuidance: { _ in
                    observations += 1
                    throw OrdinaryDirectHistoryFailure.staleTurn
                })
            Issue.record("A refused final composer must not return legacy messages")
        } catch let error as OrdinaryDirectHistoryFailure {
            #expect(error == .staleTurn)
        }
        #expect(observations == 1)
        #expect(!store.hasUnsettledOrdinaryWirePresentation(sessionID: f.stored.sessionID))
        let stored = try f.db.readOrdinaryStoredHistory(owner: f.stored, expectedStorage: f.stamp,
                                                        includeOrdinaryWireLedger: true)
        #expect(stored.entries.map(\.record.content) == ["Hello!", ""])
        #expect(stored.recordedTurns.isEmpty)
    }

    @Test("Foreign route/bridge, altered same-name schemas and retired exact phase refuse final composition")
    func deniesForeignAndRetired() throws {
        let f = try Fixture()
        let admitted = try f.admit("Hello!")
        let foreignRoute = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:2/v1",
            apiKey: nil, model: "model"), providerID: "provider", modelID: "model"))
        #expect(f.compose(admitted, route: foreignRoute).refusal == .ownerOrRouteChanged)
        let foreignBridge = DatabaseBridge(db: f.db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic-other-ga2"))
        #expect(f.compose(admitted, bridge: foreignBridge).refusal == .ownerOrRouteChanged)
        var changed = try #require(f.existing.contract.nativeTools(supported: true))
        try #require(!changed.isEmpty)
        changed[0].description += " DIFFERENT"
        #expect(f.compose(admitted, schemas: changed, useWrongSchemas: true).refusal == .toolContractChanged)
        let valid = try #require(f.compose(admitted).prepared)
        #expect(!valid.matchesRetained(scope: admitted.scope, actualRoute: f.identity,
            actualNativeTools: changed, bridge: f.bridge, snapshot: admitted.snapshot,
            turn: admitted.phase, phases: f.phases))
        try #require(f.phases.move(to: .cancelled, for: admitted.phase))
        #expect(f.compose(admitted).refusal == .phaseUnavailable)
    }
}
