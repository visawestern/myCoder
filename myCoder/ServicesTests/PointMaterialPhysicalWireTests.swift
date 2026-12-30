import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Verifies the actual wire after the actual stored prior digest read and
/// eight-worker material ordering. No mounted UI or live provider is claimed.
@MainActor
@Suite("Point compiled current-only wire with persisted material order")
struct PointMaterialPhysicalWireTests {
    enum GuidanceChange: CaseIterable, Sendable {
        case unchanged, profileAndEdition, schema
    }

    @Test("Two compiled requests preserve only the still-valid prefix; changed profile/card edition or actual schema changes the wire",
          arguments: [ContextMode.pointContext, ContextMode.orchestrator], GuidanceChange.allCases)
    func twoPhysicalRequests(mode: ContextMode, guidanceChange: GuidanceChange) async throws {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = temporary.appendingPathComponent("mycoder-guidance-prefix-" + UUID().uuidString,
                                                     isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent() == temporary)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: home) }
            catch { Issue.record("Synthetic prefix fixture cleanup failed: \(error)") }
        }
        let project = home.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = project.resolvingSymlinksInPath().path
        let sessionID = UUID().uuidString
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: sessionID, projectId: root, title: "Synthetic", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let generation = try #require(db.startupReadReceipt)
        let persisted = try db.readOrdinaryHistoryScope(sessionID: sessionID,
            expectedDirectory: root, expectedGeneration: generation)
        let host = UUID().uuidString.lowercased() + ".point-wire.invalid"
        let target = RotationTarget(providerID: "fixture-provider", baseURL: "https://" + host + "/v1",
                                    apiKey: nil, model: "fixture-model")
        let route = SendRoute.openAICompatible(baseURL: target.baseURL, apiKey: nil, model: target.model)
        let identity = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: route,
            providerID: target.providerID, modelID: target.model))
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity,
            sessionID: Data(sessionID.utf8), projectRoot: Data(root.utf8), taskID: UUID())
        let scope = try #require(TaskGuidanceOwnerReceipt.Scope(owner: owner, backendProjectEpoch: UUID(),
            backendChatEpoch: 1, bridge: ObjectIdentifier(bridge), storedOwner: persisted.owner,
            storage: persisted.storage, contextMode: mode, agentMode: .plan, route: identity,
            stage: TaskGuidanceStageContext(), verifiedStack: nil))

        let a = ContextSection(title: "Repeated evidence", body: "STABLE_ALPHA e\u{0301}")
        let b = ContextSection(title: "Repeated evidence", body: "STABLE_BETA")
        let stable = [a, b] + (3...8).map { ContextSection(title: "Stable title \($0)", body: "STABLE_BODY_\($0)") }
        let old = ContextSection(title: "Changed", body: "OLD_CHANGED_BODY")
        let removed = ContextSection(title: "Removed", body: "REMOVED_BODY")
        let changed = ContextSection(title: old.title, body: "NEW_CHANGED_BODY")
        let added = ContextSection(title: "Added", body: "NEW_ADDED_BODY")
        let firstQuery = "Research pricing alternatives ONLY_FIRST_HUMAN_QUERY"
        let secondQuery = (guidanceChange == .profileAndEdition ? "Design the software architecture"
            : "Research pricing alternatives") + " ONLY_SECOND_HUMAN_QUERY e\u{0301}"
        Wire.register(host)
        defer { Wire.remove(host) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Wire.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }
        let fallback = NoFallback()
        let transport = RotatingChatTransport(targets: [target], session: network, fallbackTransport: fallback,
            rotationSleep: { _ in throw CancellationError() })

        // First prove the actual raw human, then freeze its real plan/system/schema,
        // compile the materials, and persist the actual recorded point receipt.
        let firstDate = Date(timeIntervalSince1970: 100)
        var savedFirst = Message(id: "user-first", role: .user, content: firstQuery, parts: [.text(firstQuery)],
                                 timestamp: firstDate)
        try #require(bridge.saveMessageReportingFailure(savedFirst, sessionId: sessionID))
        let firstGuidance = try frozenGuidance(user: savedFirst, scope: scope, db: db, route: route,
                                               target: target, home: home)
        let first = await prepare(stable + [old, removed], query: firstQuery, previous: [], system: firstGuidance.text)
        var send = MessageSendInfo(modelID: target.model, providerID: target.providerID, tools: [], sentAt: firstDate)
        send.pointRequest = .init(requestID: "request-first", userID: savedFirst.id, assistantID: "assistant-first",
            mode: mode, recordedAt: firstDate, sessionID: sessionID, projectRoot: root,
            prompt: firstQuery, materials: first.materials, sources: [], omitted: 0)
        savedFirst.sendInfo = send
        try #require(bridge.saveMessageReportingFailure(savedFirst, sessionId: sessionID))
        try await post(first, guidance: firstGuidance, target: target, transport: transport)
        try #require(bridge.saveMessageReportingFailure(Message(id: "assistant-first", role: .assistant,
            content: "ONLY_PREVIOUS_ASSISTANT_REPLY", isFinished: true, timestamp: Date(timeIntervalSince1970: 101)), sessionId: sessionID))
        let current = Message(id: "user-second", role: .user, content: secondQuery, parts: [.text(secondQuery)],
                              timestamp: Date(timeIntervalSince1970: 102))
        try #require(bridge.saveMessageReportingFailure(current, sessionId: sessionID))
        let sameStorage = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root,
                                                         expectedGeneration: generation)
        try #require(sameStorage.owner == persisted.owner && sameStorage.storage == persisted.storage)
        let nextStage = guidanceChange == .profileAndEdition
            ? TaskGuidanceStageContext(scope: .newProduct, stage: .stackDecision) : scope.stage
        let nextScope = try #require(TaskGuidanceOwnerReceipt.Scope(owner: scope.owner,
            backendProjectEpoch: scope.backendProjectEpoch, backendChatEpoch: scope.backendChatEpoch,
            bridge: scope.bridge, storedOwner: scope.storedOwner, storage: scope.storage,
            contextMode: scope.contextMode, agentMode: scope.agentMode, route: scope.route,
            stage: nextStage, verifiedStack: nil))
        let secondGuidance = try frozenGuidance(user: current, scope: nextScope, db: db, route: route,
            target: target, home: home, forceAllTools: guidanceChange == .schema)
        let previous = try await bridge.preparePreviousPointMaterialReceipt(owner: scope.storedOwner,
            expectedStorage: scope.storage, currentUserID: current.id, rawAuthoredText: secondQuery,
            currentRequestID: "request-second", mode: mode)
        try #require(previous == first.materials)
        let second = await prepare([changed] + Array(stable.reversed()) + [added], query: secondQuery,
                                   previous: previous, system: secondGuidance.text)
        #expect(second.materials.prefix(8).allSatisfy { $0.status == .unchanged })
        #expect(Array(second.materials.prefix(8).map(\.key)) == first.materials.prefix(8).map(\.key))
        // Distinct actual authored rows, same exact owner/task/provenance.
        // The card is immutable first-party guidance, not an imported editorial body.
        #expect(firstGuidance.guidanceReceipt.currentRequestSHA256 != secondGuidance.guidanceReceipt.currentRequestSHA256)
        #expect(firstGuidance.guidanceReceipt.taskOwner == secondGuidance.guidanceReceipt.taskOwner)
        #expect(firstGuidance.guidanceReceipt.selectedCards.isEmpty)
        #expect(firstGuidance.guidanceReceipt.recommendation.recommendedProfile == .research)
        let firstTools = try #require(firstGuidance.nativeTools)
        let nextTools = try #require(secondGuidance.nativeTools)
        try #require(!firstTools.isEmpty && !nextTools.isEmpty)
        let schemas = try JSONValue.array(firstTools.map(\.json)).encoded()
        let nextSchemas = try JSONValue.array(nextTools.map(\.json)).encoded()
        switch guidanceChange {
        case .unchanged:
            #expect(firstGuidance.guidanceReceipt.orderedBlocks == secondGuidance.guidanceReceipt.orderedBlocks)
            #expect(secondGuidance.guidanceReceipt.selectedCards.isEmpty)
            #expect(firstGuidance.text.utf8.elementsEqual(secondGuidance.text.utf8))
            #expect(nextSchemas == schemas)
        case .profileAndEdition:
            #expect(secondGuidance.guidanceReceipt.recommendation.recommendedProfile == .projectArchitecture)
            #expect(secondGuidance.guidanceReceipt.selectedCards == [.stackDecision])
            let edition = try #require(TaskGuidanceCardPlan.cards.first { $0.id == .stackDecision })
            #expect(edition.version == 2 && secondGuidance.guidanceReceipt.orderedBlocks.last == edition.block.receipt)
            #expect(secondGuidance.text.contains(edition.text) && !firstGuidance.text.contains(edition.text))
            #expect(firstGuidance.guidanceReceipt.orderedBlocks != secondGuidance.guidanceReceipt.orderedBlocks)
            #expect(!firstGuidance.text.utf8.elementsEqual(secondGuidance.text.utf8))
        case .schema:
            #expect(firstGuidance.guidanceReceipt.orderedBlocks == secondGuidance.guidanceReceipt.orderedBlocks)
            #expect(secondGuidance.guidanceReceipt.selectedCards.isEmpty)
            #expect(firstGuidance.nativeSchemaSHA256 != secondGuidance.nativeSchemaSHA256)
            #expect(nextSchemas != schemas)
        }
        try await post(second, guidance: secondGuidance, target: target, transport: transport)

        let bodies = Wire.requests(host)
        try #require(bodies.count == 2)
        let firstWire = try physicalText(bodies[0])
        let secondWire = try physicalText(bodies[1])
        #expect(firstWire.model.utf8.elementsEqual(target.model.utf8) &&
                secondWire.model.utf8.elementsEqual(target.model.utf8))
        #expect(firstWire.system == Data(firstGuidance.text.utf8) && secondWire.system == Data(secondGuidance.text.utf8))
        #expect(firstWire.schemas == schemas && secondWire.schemas == nextSchemas)
        switch guidanceChange {
        case .unchanged:
            #expect(secondWire.system == firstWire.system && secondWire.schemas == firstWire.schemas)
        case .profileAndEdition: #expect(secondWire.system != firstWire.system)
        case .schema: #expect(secondWire.schemas != firstWire.schemas)
        }
        let sentFirst = firstWire.user
        let sentSecond = secondWire.user
        let retainedPrefix = stable.map { "## " + $0.title + "\n" + $0.body }.joined(separator: "\n\n") + "\n\n"
        #expect(sentFirst.utf8.starts(with: retainedPrefix.utf8) && sentSecond.utf8.starts(with: retainedPrefix.utf8))
        #expect(sentFirst.utf8.elementsEqual(first.preparation.modelText.utf8))
        #expect(sentSecond.utf8.elementsEqual(second.preparation.modelText.utf8))
        #expect(sentFirst.hasSuffix("## Request\n" + firstQuery))
        #expect(sentSecond.hasSuffix("## Request\n" + secondQuery))
        #expect(sentSecond.components(separatedBy: secondQuery).count == 2)
        #expect(sentSecond.contains("## Changed\n" + changed.body + "\n\n## Added\n" + added.body))
        for absent in [firstQuery, old.body, removed.body, "ONLY_PREVIOUS_ASSISTANT_REPLY", "OLD_HISTORY_NEVER_SEND"] {
            #expect(!sentSecond.contains(absent))
        }
        #expect(fallback.requests.withLock { $0 } == 0)
    }

    /// The actual persisted human supplies each fresh plan independently.
    /// The existing Plan all-tools capture is varied only in the schema control.
    private func frozenGuidance(user: Message, scope: TaskGuidanceOwnerReceipt.Scope, db: DatabaseManager,
                                route: SendRoute, target: RotationTarget, home: URL, forceAllTools: Bool = false)
        throws -> TaskGuidanceSystemComposition.Result {
        let pending = try #require(TaskGuidanceOwnerReceipt.capture(scope: scope, origin: .human,
            userID: user.id, prompt: user.content))
        let observation = try db.readTaskGuidanceLatestHuman(owner: scope.storedOwner, expectedStorage: scope.storage,
            userID: user.id, rawAuthoredText: user.content)
        let authored = try #require(TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: scope,
                                                                                   observation: observation))
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: user.content, mode: .plan,
            taskOwner: authored.pending.scope.owner, context: scope.stage)
        let expected: TaskGuidanceProfile = scope.stage.scope == .none ? .research : .projectArchitecture
        try #require(plan.receipt.recommendation.recommendedProfile == expected)
        let root = scope.storedOwner.storedDirectory
        let existing = TurnDelivery.build(route: route, userRules: "", projectRoot: root, isProject: true,
            agentMode: .plan, forceAllTools: forceAllTools, homeDirectory: home,
            message: user.content, isMyCoderProject: false,
            archive: .disabled, contextMode: scope.contextMode, capturedMCPBindings: [])
        let synthetic = CustomProvider(id: target.providerID, name: "Synthetic wire", type: .openAI,
            baseURL: target.baseURL, models: [target.model], supportsTools: true, requiresAPIKey: false)
        let supports = ProviderCapabilityGates.canUseTools(modelID: target.model, providerID: target.providerID,
            providers: [], customProviders: [synthetic])
        try #require(supports)
        let captured = try #require(existing.contract.nativeTools(supported: supports))
        try #require(!captured.isEmpty)
        let timezone = try #require(TimeZone(secondsFromGMT: 0))
        let environment = TaskGuidanceSystemComposition.Environment(workingDirectory: root,
            isGitRepository: false, capturedDate: Date(timeIntervalSince1970: 0), timeZone: timezone)
        let result = try TaskGuidanceSystemComposition.compose(guidance: plan, latestHumanPrompt: user.content,
            currentOwner: authored.pending.scope.owner, mode: .plan, contract: existing.contract,
            toolInterface: .native, environment: environment, ownerRules: "", interactionMode: .askWhenUncertain)
        #expect(result.nativeTools == captured)
        #expect(!result.text.contains(user.content))
        return result
    }

    /// Same positive intent in three languages through the real system/tool contract
    /// and physical synthetic HTTP encoder. Point profiles are composed locally here;
    /// this deliberately does not claim the not-yet-active mounted GA2 point sender.
    @Test("Final guidance wire across normal/point/orchestrator and Build/Plan/Compose, English/Russian/Thai",
          arguments: ContextMode.allCases, AgentMode.allCases)
    func exactLanguageModeWireMatrix(context: ContextMode, agent: AgentMode) async throws {
        let prompts = ["Research pricing alternatives", "Исследуй альтернативы цен", "ค้นคว้าทางเลือกด้านราคา"]
        var stableAdvice: Data?
        for prompt in prompts {
            let advice = try await languageModeCase(context: context, agent: agent, prompt: prompt)
            if let stableAdvice { #expect(stableAdvice == advice) }
            else { stableAdvice = advice }
        }
    }

    /// - Input: one actual human and independently chosen agent/context mode.
    /// - Output: one isolated physical fake request, exact roles/text and tools.
    /// - What: no provider, project outside scratch, user DB, or real tool calls.
    /// - Dependencies: persisted authored receipt, actual TurnDelivery/H05/point compiler.
    func languageModeCase(context: ContextMode, agent: AgentMode, prompt: String,
                          expected: PointMaterialMixedIntentWireTests.Expectation = .init()) async throws -> Data {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = temporary.appendingPathComponent("mycoder-guidance-language-" + UUID().uuidString,
                                                        isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent() == temporary)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: home) }
            catch { Issue.record("Synthetic language fixture cleanup failed: \(error)") }
        }
        let project = home.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let rule = "SYNTHETIC_PROJECT_RULE_LANGUAGE_MATRIX"
        try rule.write(to: project.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = project.resolvingSymlinksInPath().path
        let sessionID = UUID().uuidString
        try db.insertProject(id: root, name: "Synthetic language project", path: root)
        try db.insertSession(id: sessionID, projectId: root, title: "Synthetic language", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let generation = try #require(db.startupReadReceipt)
        let persisted = try db.readOrdinaryHistoryScope(sessionID: sessionID,
            expectedDirectory: root, expectedGeneration: generation)
        let priorHuman = "MATRIX_PRIOR_HUMAN_167"
        let priorAssistant = "MATRIX_PRIOR_ASSISTANT_167"
        let priorUser = Message(id: "first-" + UUID().uuidString, role: .user, content: priorHuman,
            parts: [.text(priorHuman)], isFinished: true)
        try #require(bridge.saveMessageReportingFailure(priorUser, sessionId: sessionID))
        try #require(bridge.saveMessageReportingFailure(.init(role: .assistant, content: priorAssistant,
            parts: [.text(priorAssistant)], isFinished: true), sessionId: sessionID))
        let host = UUID().uuidString.lowercased() + ".point-wire.invalid"
        let target = RotationTarget(providerID: "fixture-provider", baseURL: "https://" + host + "/v1",
                                    apiKey: nil, model: "fixture-model")
        let route = SendRoute.openAICompatible(baseURL: target.baseURL, apiKey: nil, model: target.model)
        let routeID = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: route,
            providerID: target.providerID, modelID: target.model))
        let taskID = UUID()
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity,
            sessionID: Data(sessionID.utf8), projectRoot: Data(root.utf8), taskID: taskID)
        let scope = try #require(TaskGuidanceOwnerReceipt.Scope(owner: owner, backendProjectEpoch: UUID(),
            backendChatEpoch: 1, bridge: ObjectIdentifier(bridge), storedOwner: persisted.owner,
            storage: persisted.storage, contextMode: context, agentMode: agent, route: routeID,
            stage: expected.stage, verifiedStack: nil))
        let human = Message(id: taskID.uuidString, role: .user, content: prompt,
                            parts: [.text(prompt)], isFinished: true)
        let pending = try #require(TaskGuidanceOwnerReceipt.capture(scope: scope, origin: .human,
            userID: human.id, prompt: prompt))
        try #require(bridge.saveMessageReportingFailure(human, sessionId: sessionID))
        let raw = try db.readTaskGuidanceLatestHuman(owner: persisted.owner,
            expectedStorage: persisted.storage, userID: human.id, rawAuthoredText: prompt)
        let authored = try #require(TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: scope, observation: raw))
        let continuation: TaskGuidanceProfileSelection.ContinuationReceipt? = expected.foreignPrior
            ? .init(owner: .init(sceneID: owner.sceneID, sceneVisit: owner.sceneVisit, feedVisit: owner.feedVisit,
                databaseVisit: owner.databaseVisit, sessionID: owner.sessionID, projectRoot: owner.projectRoot,
                taskID: UUID()), priorProfile: .repair) : nil
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: agent,
            taskOwner: owner, context: expected.stage, explicitChoice: expected.explicitChoice,
            continuation: continuation)
        #expect(plan.receipt.recommendation.requestedProfile == expected.requested)
        #expect(plan.receipt.recommendation.recommendedProfile == expected.profile)
        #expect(plan.receipt.selectedCards == expected.cards)
        #expect(plan.receipt.recommendation.blockedByLatestRequest == expected.vetoed)
        #expect(plan.receipt.recommendation.blockedByReadOnlyMode == (expected.requested.isExecutionOriented && agent != .build))
        if expected.foreignPrior {
            #expect(plan.receipt.recommendation.source != .continuationReceipt)
        }
        let existing = TurnDelivery.build(route: route, userRules: "", projectRoot: root, isProject: true,
            agentMode: agent, homeDirectory: home, message: prompt, isMyCoderProject: false,
            archive: .disabled, contextMode: context, capturedMCPBindings: [])
        let synthetic = CustomProvider(id: target.providerID, name: "Synthetic wire", type: .openAI,
            baseURL: target.baseURL, models: [target.model], supportsTools: true, requiresAPIKey: false)
        let supports = ProviderCapabilityGates.canUseTools(modelID: target.model, providerID: target.providerID,
            providers: [], customProviders: [synthetic])
        try #require(supports)
        let schemas = existing.contract.nativeTools(supported: supports)
        let interface: TaskGuidanceSystemComposition.ToolInterface = schemas != nil
            ? .native : (existing.contract.names.isEmpty ? .textOnly : .emulated)
        let environment = TaskGuidanceSystemComposition.Environment(workingDirectory: root,
            isGitRepository: false, capturedDate: Date(timeIntervalSince1970: 0),
            timeZone: try #require(TimeZone(secondsFromGMT: 0)))
        if agent != .build {
            let denied = [WebEmulatedTool.gitCommit, .gitPush, .gitCheckout, .task]
            #expect(existing.contract.tools.allSatisfy { PlanModeToolPolicy.advertises($0, mode: agent) })
            #expect(existing.contract.tools.allSatisfy { !denied.contains($0) })
            let diskWrite = WebToolCall(name: "write_file", arguments: ["path": "Sources/Fixture.swift", "content": "fixture"])
            #expect(PlanModeToolPolicy.decision(for: diskWrite, mode: agent) != .execute)
        }
        if agent == .compose {
            let denied = [WebEmulatedTool.writeFile, .editFile, .appendFile, .todoWrite, .taskCreate, .taskUpdate]
            #expect(existing.contract.tools.allSatisfy { !denied.contains($0) })
        }
        if context == .normal {
            try await ordinaryLanguageCase(db: db, bridge: bridge, scope: scope, authored: authored, plan: plan,
                human: human, existing: existing, target: target, environment: environment,
                previous: [priorHuman, priorAssistant], schemas: schemas, interface: interface)
        } else {
            let composed = try TaskGuidanceSystemComposition.compose(guidance: plan, latestHumanPrompt: prompt,
                currentOwner: owner, mode: agent, contract: existing.contract,
                toolInterface: interface, environment: environment, ownerRules: "", interactionMode: .askWhenUncertain)
            #expect(composed.nativeTools == schemas)
            #expect(composed.guidanceReceipt == plan.receipt)
            #expect(composed.text.utf8.starts(with: plan.renderedText.utf8))
            let compiled = SendContextPreparationLogic.prepare(message: prompt, records: [], projectPath: root,
                isEnabled: true, priorTurns: [.init(role: "user", content: priorHuman, isFinished: true),
                    .init(role: "assistant", content: priorAssistant, isFinished: true)], isPlanMode: agent == .plan,
                systemPrompt: composed.text, toolNames: existing.contract.names, skillsDirectory: home,
                graphRead: .owned(database: db, scope: persisted), language: expected.uiLanguage)
            let ordered = await PointMaterialPreparation.prepare(compiled, previous: [], workers: 8)
            let current = ordered.preparation
            try #require(current.onlyCurrentRequest && current.pack != nil)
            let heading = expected.uiLanguage == .russian ? "Запрос" : "Request"
            #expect(current.modelText.hasSuffix("## " + heading + "\n" + prompt))
            #expect(current.modelText.contains(rule))
            #expect(!current.modelText.contains(priorHuman) && !current.modelText.contains(priorAssistant))
            let parts = MessagePartsBuilder.build(text: current.modelText, files: [], images: [])
                .compactMap(\.openAICompatible)
            let rows = ChatHistoryBuilder.messages(systemPrompt: composed.text, priorTurns: [],
                userText: current.modelText, parts: parts)
            let body = try await matrixPost(rows, schemas: schemas, target: target)
            try checkLanguageBody(body, system: composed.text, roles: ["system", "user"],
                current: current.modelText, original: prompt, prior: [], schemas: schemas)
        }
        return Data(plan.renderedText.utf8)
    }

    /// Use the actual ordinary stored-history gate and final composition;
    /// no fixed last-N, point filtering or synthesized history roles.
    private func ordinaryLanguageCase(db: DatabaseManager, bridge: DatabaseBridge,
        scope: TaskGuidanceOwnerReceipt.Scope, authored: TaskGuidanceOwnerReceipt.AuthoredObservation,
        plan: TaskGuidanceCardPlan.Plan, human: Message, existing: TurnDelivery.Instruction,
        target: RotationTarget, environment: TaskGuidanceSystemComposition.Environment,
        previous: [String], schemas: [ToolSchema]?, interface: TaskGuidanceSystemComposition.ToolInterface) async throws {
        let phases = TurnPhaseCenter()
        let session = scope.storedOwner.sessionID
        let shell = UUID().uuidString
        let turn = phases.begin(sessionID: session, assistantID: shell)
        try db.insertMessage(id: shell, sessionId: session, role: "assistant", content: "", isFinished: false)
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
        store.currentSessionID = session
        let prepared = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: human.id, directory: scope.storedOwner.storedDirectory,
                rawAuthoredText: human.content, knownNotices: []), turn: turn, modelText: human.content,
            directParts: [], system: existing.text, dialect: .native, bridge: bridge, store: store, phases: phases,
            resolveGuidance: { snapshot in
                let result = TaskGuidanceFinalComposition.bindAndCompose(authored: authored, plan: plan,
                    latestHumanPrompt: human.content, scope: scope, actualRoute: scope.route, bridge: bridge,
                    snapshot: snapshot, turn: turn, phases: phases, existing: existing, actualNativeTools: schemas,
                    toolInterface: interface, environment: environment, ownerRules: "", interactionMode: .askWhenUncertain)
                return try #require(result.prepared)
            })
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }
        let final = try #require(prepared.taskGuidance)
        #expect(final.guidance == plan.receipt)
        #expect(final.instruction.text.utf8.starts(with: plan.renderedText.utf8))
        let body = try await matrixPost(prepared.messages, schemas: final.advertisedNativeTools, target: target,
            authorize: { _ in try prepared.admitDispatch(store: store, phases: phases) })
        try checkLanguageBody(body, system: final.instruction.text, roles: ["system", "user", "assistant", "user"],
            current: human.content, original: human.content, prior: previous, schemas: schemas)
    }

    /// Every intercepted request stays inside the existing URLProtocol; the
    /// no-fallback transport and exact one physical body are explicit witnesses.
    private func matrixPost(_ rows: [DirectChatMessage], schemas: [ToolSchema]?, target: RotationTarget,
                            authorize: (@MainActor @Sendable (RotationTarget) throws -> Void)? = nil) async throws -> Data {
        let host = try #require(URL(string: target.baseURL)?.host)
        Wire.register(host)
        defer { Wire.remove(host) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Wire.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }
        let fallback = NoFallback()
        let transport = RotatingChatTransport(targets: [target], authorizeTarget: authorize, session: network,
            fallbackTransport: fallback, rotationSleep: { _ in throw CancellationError() })
        var events: [TransportEvent] = []
        for try await event in try await transport.stream(.init(messages: rows, model: target.model, tools: schemas)) {
            events.append(event)
        }
        #expect(events.contains(.text("fixture")) && events.contains(.finish(reason: "stop")))
        #expect(fallback.requests.withLock { $0 } == 0)
        try #require(Wire.requests(host).count == 1)
        return try #require(Wire.requests(host).first)
    }

    /// Inspect actual JSON rather than relying on display strings or text grep.
    private func checkLanguageBody(_ body: Data, system: String, roles: [String], current: String,
                                   original: String, prior: [String], schemas: [ToolSchema]?) throws {
        let object = try #require(try JSONValue.decode(body).objectValue)
        let rows = try #require(object["messages"]?.arrayValue)
        let messages = try rows.map { try #require($0.objectValue) }
        #expect(messages.compactMap { $0["role"]?.stringValue } == roles)
        let sys = try #require(messages.first?["content"]?.stringValue)
        #expect(sys.utf8.elementsEqual(system.utf8))
        #expect(sys.components(separatedBy: TaskGuidanceProfileSelection.responseLanguageInvariant).count == 2)
        #expect(!sys.contains(original))
        let payload = try matrixText(try #require(messages.last?["content"]))
        #expect(payload.utf8.elementsEqual(current.utf8))
        #expect(payload.components(separatedBy: original).count == 2)
        if !prior.isEmpty {
            let historical = try messages.dropFirst().dropLast().map { try matrixText(try #require($0["content"])) }
            #expect(historical.map { Data($0.utf8) } == prior.map { Data($0.utf8) })
        }
        #expect(object["tools"] == schemas.map { .array($0.map(\.json)) })
    }

    /// Both actual OpenAI text encodings are legal. Do not mistake a single
    /// native text part for an extra role or accept an image/multi-part here.
    private func matrixText(_ value: JSONValue) throws -> String {
        if let plain = value.stringValue { return plain }
        let parts = try #require(value.arrayValue)
        try #require(parts.count == 1 && parts[0].objectValue?["type"]?.stringValue == "text")
        return try #require(parts[0].objectValue?["text"]?.stringValue)
    }

    private func prepare(_ evidence: [ContextSection], query: String,
                         previous: [PointRequestSnapshot.Material], system: String) async -> PointMaterialPreparation.Result {
        let sections = [ContextSection(title: "Запрос", body: query),
                        ContextSection(title: "История чата", body: "OLD_HISTORY_NEVER_SEND")] + evidence
        let pack = CompiledContextPack(sections: sections, citations: [], unknowns: [],
            manifest: .init(included: [], dropped: [], considered: 0), estimatedTokens: 0,
            text: "SYNTHETIC_INPUT", memoryIDs: [], ledgerSummary: nil, planStatus: nil,
            systemPrompt: system, language: .english)
        return await PointMaterialPreparation.prepare(.init(modelText: pack.text, pack: pack, status: .compiled),
                                                      previous: previous, workers: 8)
    }

    private func post(_ result: PointMaterialPreparation.Result, guidance: TaskGuidanceSystemComposition.Result,
                      target: RotationTarget, transport: RotatingChatTransport) async throws {
        try #require(result.preparation.onlyCurrentRequest)
        let compiledSystem = try #require(result.preparation.pack?.systemPrompt)
        try #require(compiledSystem.utf8.elementsEqual(guidance.text.utf8))
        let text = result.preparation.modelText
        let parts = MessagePartsBuilder.build(text: text, files: [], images: []).compactMap(\.openAICompatible)
        let messages = ChatHistoryBuilder.messages(systemPrompt: guidance.text, priorTurns: [], userText: text, parts: parts)
        var events: [TransportEvent] = []
        for try await event in try await transport.stream(.init(messages: messages, model: target.model,
                                                                 tools: guidance.nativeTools)) {
            events.append(event)
        }
        #expect(events.contains(.text("fixture")) && events.contains(.finish(reason: "stop")))
    }

    private func physicalText(_ body: Data) throws -> (model: String, system: Data, schemas: Data, user: String) {
        let object = try #require(try JSONValue.decode(body).objectValue)
        let rows = try #require(object["messages"]?.arrayValue)
        let messages = try rows.map { try #require($0.objectValue) }
        try #require(messages.count == 2 && messages.compactMap { $0["role"]?.stringValue } == ["system", "user"])
        let model = try #require(object["model"]?.stringValue)
        let system = try #require(messages.first?["content"]?.stringValue)
        let content = try #require(messages.last?["content"]?.arrayValue)
        try #require(content.count == 1 && content[0].objectValue?["type"]?.stringValue == "text")
        let user = try #require(content[0].objectValue?["text"]?.stringValue)
        let tools = try #require(object["tools"]?.arrayValue)
        try #require(!tools.isEmpty)
        return (model, Data(system.utf8), try JSONValue.array(tools).encoded(), user)
    }

    private final class NoFallback: DirectChatTransport, Sendable {
        let requests = Mutex<Int>(0)
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            requests.withLock { $0 += 1 }; return nil
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            requests.withLock { $0 += 1 }; return nil
        }
    }

    private final class Wire: URLProtocol {
        private static let captured = Mutex<[String: [Data]]>([:])
        static func register(_ host: String) { captured.withLock { $0[host] = [] } }
        static func requests(_ host: String) -> [Data] { captured.withLock { $0[host] ?? [] } }
        static func remove(_ host: String) { captured.withLock { _ = $0.removeValue(forKey: host) } }
        // Every request from this isolated ephemeral session is intercepted;
        // unexpected URLs are refused, not forwarded to the network.
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, let host = url.host, url.path == "/v1/chat/completions",
                  request.httpMethod == "POST", url.scheme == "https" else { refuse(); return }
            var bytes = request.httpBody ?? Data()
            if request.httpBody == nil, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                let capacity = 4096
                var buffer = [UInt8](repeating: 0, count: capacity)
                while true {
                    let count = stream.read(&buffer, maxLength: capacity)
                    if count < 0 { refuse(); return }
                    if count == 0 { break }
                    bytes.append(contentsOf: buffer.prefix(count))
                }
            }
            let accepted = Self.captured.withLock { scripts -> Bool in
                guard var rows = scripts[host], rows.count < 2, !bytes.isEmpty else { return false }
                rows.append(bytes); scripts[host] = rows; return true
            }
            guard accepted, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]) else { refuse(); return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("""
                data: {"choices":[{"delta":{"content":"fixture"}}]}

                data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

                data: [DONE]

                """.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        private func refuse() { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)) }
        override func stopLoading() {}
    }
}
