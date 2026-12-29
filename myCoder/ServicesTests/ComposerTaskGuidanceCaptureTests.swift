import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Initial saved composer guidance uses bounded physical authorship")
struct ComposerTaskGuidanceCaptureTests {
    private typealias Scope = TaskGuidanceOwnerReceipt.Scope

    @MainActor
    private struct Fixture {
        let bridge: DatabaseBridge
        let saved: OrdinaryStoredHistoryScope
        let route: TaskGuidanceOwnerReceipt.RouteIdentity
        let task = UUID()
        let scene = UUID()
        let mount = UUID()
        let feed = UUID()
        let projectEpoch = UUID()
        let phases = TurnPhaseCenter()
        let sendInfo = MessageSendInfo(parameters: .init(maxTokens: 100), modelID: "mock",
            providerID: "mock-provider", tools: [], sentAt: Date(timeIntervalSince1970: 42))

        init(standalone: Bool) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let root = standalone ? ChatSession.standaloneProjectKey : "/synthetic/composer-guidance"
            let project = standalone ? ChatSession.standaloneProjectKey : "synthetic-project"
            if !standalone { try db.insertProject(id: project, name: "Synthetic", path: root) }
            try db.insertSession(id: "saved-chat", projectId: project, title: "Synthetic", directory: root)
            let generation = try #require(db.startupReadReceipt)
            saved = try db.readOrdinaryHistoryScope(sessionID: "saved-chat", expectedDirectory: root,
                expectedGeneration: generation)
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic"))
            route = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(
                route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "mock"),
                providerID: "mock-provider", modelID: "mock"))
        }

        /// - Input: optional changed epoch, actual saved owner and stage.
        /// - Output: exact scope for this synthetic host boundary.
        /// - What: use real DB generation and same preassigned capture ID.
        /// - Dependencies: TaskGuidanceOwnerReceipt.Scope.
        func scope(chatEpoch: UInt64 = 1, sceneVisit: UUID? = nil,
                   stage: TaskGuidanceStageContext = TaskGuidanceStageContext()) throws -> Scope {
            let standalone = saved.owner.storedProjectID == ChatSession.standaloneProjectKey
            let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: sceneVisit ?? mount,
                feedVisit: feed, databaseVisit: saved.storage.generation.guidanceVisitIdentity,
                sessionID: Data(saved.owner.sessionID.utf8),
                projectRoot: standalone ? nil : Data(saved.owner.storedDirectory.utf8), taskID: task)
            return try #require(Scope(owner: owner, backendProjectEpoch: projectEpoch, backendChatEpoch: chatEpoch,
                bridge: ObjectIdentifier(bridge), storedOwner: saved.owner, storage: saved.storage,
                contextMode: .normal, agentMode: .build, route: route, stage: stage, verifiedStack: nil))
        }

        /// - Input: preassigned actual row ID and raw prompt.
        /// - Output: persisted row through actual ordinary serializer.
        /// - What: no assistant phase or provider call.
        /// - Dependencies: MessagePartsBuilder, DatabaseBridge.
        func append(id: String, prompt: String) throws {
            let message = Message(id: id, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []), sendInfo: sendInfo)
            try #require(!message.isFinished)
            try #require(bridge.saveMessageReportingFailure(message, sessionId: saved.owner.sessionID))
        }
    }

    @Test("Advisory direct identity uses actual route precedence without touching secure credentials")
    func keylessRouteIdentity() throws {
        let custom = CustomProvider(id: "synthetic-cloud", name: "Synthetic", type: .openAI,
            baseURL: "http://127.0.0.1:1/v1")
        let model = "synthetic-model"
        var lookups = 0
        let route = SendRouteResolver.route(selectedProviderID: custom.id, selectedModel: model,
            serverConnected: false, isACP: false, customProviders: [custom], localProviders: [],
            credentialLookup: { provider in
                lookups += 1
                #expect(provider.id == custom.id)
                return " SYNTHETIC_ONLY "
            })
        #expect(lookups == 1)
        #expect(route == .openAICompatible(baseURL: custom.baseURL, apiKey: "SYNTHETIC_ONLY", model: model))
        let expected = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: route,
            providerID: custom.id, modelID: model))
        let keyless = SendRouteResolver.route(selectedProviderID: custom.id, selectedModel: model,
            serverConnected: false, isACP: false, customProviders: [custom], localProviders: [],
            credentialLookup: nil)
        #expect(keyless == .openAICompatible(baseURL: custom.baseURL, apiKey: nil, model: model))
        #expect(ComposerTaskGuidanceCapture.directRouteIdentity(provider: custom.id, model: model,
            serverConnected: false, isACP: false, custom: [custom], local: [], serverProviderIDs: []) == expected)
        let local = LocalProviderConfig(id: custom.id, kind: .strata, host: "127.0.0.1", port: 8399)
        let localRoute = SendRouteResolver.route(selectedProviderID: custom.id, selectedModel: model,
            serverConnected: false, isACP: false, customProviders: [custom], localProviders: [local],
            credentialLookup: { _ in
                lookups += 1
                return "unexpected"
            })
        #expect(lookups == 1)
        let expectedLocal = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: localRoute,
            providerID: custom.id, modelID: model))
        #expect(ComposerTaskGuidanceCapture.directRouteIdentity(provider: custom.id, model: model,
            serverConnected: false, isACP: false, custom: [custom], local: [local], serverProviderIDs: []) == expectedLocal)
        #expect(ComposerTaskGuidanceCapture.directRouteIdentity(provider: custom.id, model: model,
            serverConnected: false, isACP: true, custom: [custom], local: [], serverProviderIDs: []) == nil)
        #expect(ComposerTaskGuidanceCapture.directRouteIdentity(provider: "serve", model: model,
            serverConnected: true, isACP: false, custom: [], local: [], serverProviderIDs: ["serve"]) == nil)
    }

    @Test("Real standalone sentinel pair or absent pair, never mixed or foreign; project bytes exact")
    func exactSavedRoot() throws {
        let project = try Fixture(standalone: false)
        let standalone = try Fixture(standalone: true)
        let sentinel = ChatSession.standaloneProjectKey
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: sentinel, projectPath: sentinel,
            owner: standalone.saved.owner) == .standalone)
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: nil, projectPath: nil,
            owner: standalone.saved.owner) == .standalone)
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: sentinel, projectPath: nil,
            owner: standalone.saved.owner) == nil)
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: nil, projectPath: sentinel,
            owner: standalone.saved.owner) == nil)
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: "other", projectPath: sentinel,
            owner: standalone.saved.owner) == nil)
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: project.saved.owner.storedProjectID,
            projectPath: project.saved.owner.storedDirectory, owner: project.saved.owner)
            == .project(Data(project.saved.owner.storedDirectory.utf8)))
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: "foreign",
            projectPath: project.saved.owner.storedDirectory, owner: project.saved.owner) == nil)
        #expect(ComposerTaskGuidanceCapture.savedRoot(projectID: project.saved.owner.storedProjectID,
            projectPath: project.saved.owner.storedDirectory + "/", owner: project.saved.owner) == nil)
    }

    @Test("Actual composer handoff keeps only the exact plain user task and commits via the actual MessageStore")
    func actualHandoff() async throws {
        let f = try Fixture(standalone: true)
        let scope = try f.scope()
        let prompt = "Brainstorm possibilities e\u{0301}"
        let capture = try #require(ComposerTaskGuidanceCapture.capture(scope: scope, prompt: prompt))
        let handoff = ComposerTurnHandoff(text: prompt, files: [], images: [],
            sessionID: f.saved.owner.sessionID, includeGuide: nil, taskGuidance: capture)
        var retained: ComposerTaskGuidanceCapture?
        let delivered = await handoff.deliver { payload in retained = payload.taskGuidance }
        #expect(delivered)
        let original = try #require(retained)
        #expect(original.pending == capture.pending)
        let foreign = ComposerTurnHandoff(text: prompt, files: [], images: [],
            sessionID: "foreign", includeGuide: nil, taskGuidance: capture)
        #expect(foreign.taskGuidance == nil)
        let changed = ComposerTurnHandoff(text: "Brainstorm possibilities é", files: [], images: [],
            sessionID: f.saved.owner.sessionID, includeGuide: nil, taskGuidance: capture)
        #expect(changed.taskGuidance == nil)
        let attached = ComposerTurnHandoff(text: prompt, files: [FileInfo(name: "fixture.txt", type: .unknown)],
            images: [], sessionID: f.saved.owner.sessionID, includeGuide: nil, taskGuidance: capture)
        #expect(attached.taskGuidance == nil)
        let store = MessageStore(bridge: f.bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = f.saved.owner.sessionID
        store.append(Message(id: original.userID, role: .user, content: prompt,
            parts: MessagePartsBuilder.displayParts(text: prompt, images: []), sendInfo: f.sendInfo),
            to: f.saved.owner.sessionID)
        #expect(!store.hasUnsavedHistoryChanges)
        let storedProof = try original.prepare(scope: scope, prompt: prompt, bridge: f.bridge)
        let proof = try #require(storedProof)
        #expect(proof.authored.pending == capture.pending)
        #expect(proof.plan.receipt.selectedCards.isEmpty)
        #expect(f.phases.turn(for: f.saved.owner.sessionID) == nil)
    }

    @Test("Preassigned human row requires actual persistence and same exact capture",
          arguments: [false, true])
    func preassignedHuman(standalone: Bool) throws {
        let f = try Fixture(standalone: standalone)
        let scope = try f.scope()
        let prompt = "Brainstorm possibilities e\u{0301}"
        let capture = try #require(ComposerTaskGuidanceCapture.capture(scope: scope, prompt: prompt))
        #expect(capture.userID == f.task.uuidString)
        #expect(capture.pending.human.origin == .human)
        #expect(f.phases.turn(for: f.saved.owner.sessionID) == nil)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try capture.prepare(scope: scope, prompt: prompt, bridge: f.bridge)
        }
        try f.append(id: capture.userID, prompt: prompt)
        let storedProof = try capture.prepare(scope: scope, prompt: prompt, bridge: f.bridge)
        let observed = try #require(storedProof)
        #expect(observed.authored.pending == capture.pending)
        #expect(observed.plan.receipt.taskOwner == scope.owner)
        #expect(observed.plan.receipt.currentRequestSHA256 == capture.pending.human.promptSHA256)
        #expect(observed.plan.receipt.recommendation.recommendedProfile == .brainstorm)
        #expect(observed.plan.receipt.selectedCards.isEmpty)
        #expect(f.phases.turn(for: f.saved.owner.sessionID) == nil)
        let leftReturned = try f.scope(chatEpoch: 3)
        #expect(try capture.prepare(scope: leftReturned, prompt: prompt, bridge: f.bridge) == nil)
        let remounted = try f.scope(sceneVisit: UUID())
        #expect(try capture.prepare(scope: remounted, prompt: prompt, bridge: f.bridge) == nil)
        #expect(try capture.prepare(scope: scope, prompt: "Brainstorm possibilities é", bridge: f.bridge) == nil)
        #expect(ComposerTaskGuidanceCapture.capture(scope: scope, prompt: "/generated instruction") == nil)
        #expect(ComposerTaskGuidanceCapture.capture(scope: scope, prompt: "  /generated instruction") == nil)
        let unverifiedStage = try f.scope(stage: .init(scope: .existingChange, stage: .verifyAtom))
        #expect(ComposerTaskGuidanceCapture.capture(scope: unverifiedStage, prompt: prompt) == nil)
        try f.append(id: UUID().uuidString, prompt: "A newer authored request")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try capture.prepare(scope: scope, prompt: prompt, bridge: f.bridge)
        }
    }
}
