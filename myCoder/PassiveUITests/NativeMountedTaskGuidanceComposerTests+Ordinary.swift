#if DEBUG
import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

extension NativeMountedTaskGuidanceComposerTests {
    /// - Input: actual mounted composer after the real persisted human append.
    /// - Output: exact final profile through an isolated fake POST for the project discussion case.
    /// - What: exercise the mounted host, real shell, H05 read and dispatch-owner rejection.
    /// - Dependencies: ordinary guidance host, DirectChatClient serializer and H05 binding.
    func verifyBoundHost(panel: ChatPanelView, state: AppState, store: MessageStore,
                                 prepared: DirectSendPreparationResult, prompt: String,
                                 expectedProfile: TaskGuidanceProfile,
                                 languageScenario: CanonicalGuidanceLanguageScenario? = nil,
                                 lineageExercise: Bool = false, ordinaryStackStale: Bool = false) async throws {
        let primary = try #require(prepared.capturedRoute.primary)
        let predecessor = try #require(prepared.ordinaryPredecessorScope)
        let session = try #require(prepared.sendSessionID)
        // The production contract builder, excluding the legacy global prompt
        // archive so the fixture never initializes or reads the real profile.
        let projectless = prepared.capturedProjectRoot.isEmpty
        let instruction = TurnDelivery.build(route: prepared.capturedRoute.route,
            userRules: prepared.capturedParameters.systemPrompt ?? "",
            projectRoot: projectless ? "" : prepared.capturedToolRoot, isProject: !projectless, agentMode: prepared.agentMode,
            homeDirectory: state.registryHomeDirectory, message: prompt,
            archive: .disabled, contextMode: .normal,
            capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        let context = SendContextPreparationLogic.prepare(message: prompt, records: [],
            projectPath: prepared.capturedProjectRoot, isEnabled: false)
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let host = try #require(panel.makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: prompt,
            preparation: context, instruction: instruction, initialPlainComposer: true,
            capturedDate: Date(timeIntervalSince1970: 0), timeZone: utc, finishReport: { _, _ in nil }))
        #expect(host.currentScope(panel: panel, primary: primary) == host.provisional.authored.pending.scope)
        #expect(host.environment.workingDirectory == (projectless ? nil : prepared.capturedProjectRoot))
        #expect(!host.environment.isGitRepository)
        if !projectless {
            #expect(instruction.directProjectEnvironment?.workingDirectory == prepared.capturedProjectRoot)
        }
        // The actual composer updates its persisted human metadata before the assistant shell.
        let humanID = try #require(prepared.appendedUserMessageID)
        store.update(id: humanID, in: session) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: [])
                + SendContextPreparationLogic.contextParts(context)
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
        }
        // Final H05 binding below checks the original authored row and exact text-part identity.
        let phase = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: session, assistantID: prepared.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        guard case .ordinary(let admission) = prepared.directHistoryAdmission(rawText: prompt, warning: nil) else {
            Issue.record("Actual composer should keep ordinary history admission")
            return
        }
        let schemas = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: primary.model, providerID: primary.providerID,
            providers: state.serverProviders, customProviders: state.customProviders))
        let directParts = MessagePartsBuilder.build(text: context.modelText, files: [], images: [])
            .compactMap(\.openAICompatible)
        let bound = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn,
            modelText: context.modelText, directParts: directParts, system: instruction.text,
            dialect: schemas == nil ? .text : .native, bridge: state.databaseBridge, store: store, phases: phase,
            expectedScope: predecessor, resolveGuidance: { snapshot in
                try host.resolve(panel: panel, primary: primary, snapshot: snapshot, turn: turn, phases: phase,
                                 instruction: instruction, nativeTools: schemas)
            })
        defer { store.unbindOrdinaryWirePresentation(bound.binding) }
        let final = try #require(bound.taskGuidance)
        let body = DirectChatClient.requestBody(model: primary.model, messages: bound.messages,
                                                stream: true, tools: schemas)
        let json = try #require(body.objectValue)
        #expect(final.guidance.recommendation.recommendedProfile == expectedProfile)
        #expect(final.instruction.contract.names == instruction.contract.names && final.advertisedNativeTools == schemas)
        #expect(instruction.contract.capturedAdmission != nil && final.instruction.contract.capturedAdmission != nil)
        let unknown = WebToolCall(name: "ga3_unadvertised_fixture", arguments: [:])
        #expect(final.instruction.contract.capturedAdmission?.decision(for: unknown, liveMCP: .absent)
                == .refused(.unknownName))
        #expect(bound.systemPrompt == final.instruction.text && bound.systemPrompt != instruction.text)
        #expect(final.instruction.directProjectEnvironment == instruction.directProjectEnvironment)
        #expect(bound.systemPrompt.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(bound.systemPrompt.contains(projectless ? "No project selected." : "Working directory (JSON string):"))
        if !projectless { #expect(bound.systemPrompt.contains("Git repository: no")) }
        if expectedProfile == .brainstorm { #expect(!bound.systemPrompt.contains("TDD")) }
        else { #expect(bound.systemPrompt.contains(TurnDelivery.projectWorkflow)) }
        if !projectless && prepared.agentMode == .build && expectedProfile.isExecutionOriented {
            #expect(bound.systemPrompt.contains("≥95% measured line coverage of each changed module"))
            #expect(bound.systemPrompt.contains("changed executable-line coverage separately"))
            #expect(final.instruction.blocks.filter { $0.title == "engineering-coverage-measurement" }.count == 1)
        } else {
            #expect(!final.instruction.blocks.contains { $0.title == "engineering-coverage-measurement" })
        }
        #expect(bound.messages.map(\.role) == ["system", "user"])
        #expect(bound.messages.map(\.content) == [bound.systemPrompt, prompt])
        #expect(bound.messages.last?.content.utf8.elementsEqual(prompt.utf8) == true)
        #expect(json["messages"] == .array(bound.messages.map { $0.openAIWireJSON() }))
        let journal = panel.finalTaskGuidanceJournalSummary(final.instruction, receipt: final.guidance)
        #expect(journal.contains("Task guidance profile: " + expectedProfile.rawValue))
        #expect(panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: prepared.capturedToolRoot,
            isProjectless: projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        #expect(!panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: nil,
            isProjectless: projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        #expect(!panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: prepared.capturedToolRoot,
            isProjectless: !projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        // One actual mounted project per context enters an isolated physical
        // encoder. This fixture never delivers the response to production UI.
        if lineageExercise {
            try await verifyGenuineContinuation(panel: panel, state: state, store: store, prepared: prepared,
                bound: bound, prompt: prompt, host: host, primary: primary, turn: turn, ordinaryStackStale: ordinaryStackStale)
            return
        }
        let checksPhysical = !projectless && (expectedProfile == .brainstorm || expectedProfile.isExecutionOriented || languageScenario != nil)
        let positiveFence = OrdinaryTaskGuidanceDispatchFence()
        if checksPhysical {
            let canonical = try languageScenario?.expectation(plan: host.provisional.plan, mode: prepared.agentMode,
                                                               projectRoot: prepared.capturedProjectRoot, point: false)
            try await MountedGuidancePhysicalEvidence.accepted(target: primary, messages: bound.messages,
                tools: schemas, preparation: context, rawPrompt: prompt, canonical: canonical,
                defaults: state.defaults, authorize: { target in
                    let local = LocalProviderLogic.load(defaults: state.defaults)
                    try DirectRequestDispatch.validate(primary, custom: state.customProviders, local: local)
                    try DirectRequestDispatch.validate(target, custom: state.customProviders, local: local)
                    try bound.admitDispatch(store: store, phases: phase)
                    try positiveFence.authorize(host, panel: panel, primary: primary, target: target)
                })
        }
        try verifyPendingHostFence(host, primary: primary, panel: panel, state: state, store: store, bound: bound)
        if checksPhysical {
            // Fresh first-dispatch fence: no first-start is fabricated for
            // this declined synthetic attempt after the picker changed.
            let staleFence = OrdinaryTaskGuidanceDispatchFence()
            try await MountedGuidancePhysicalEvidence.denied(target: primary, messages: bound.messages,
                tools: schemas, defaults: state.defaults, authorize: { target in
                    let local = LocalProviderLogic.load(defaults: state.defaults)
                    try DirectRequestDispatch.validate(primary, custom: state.customProviders, local: local)
                    try DirectRequestDispatch.validate(target, custom: state.customProviders, local: local)
                    try bound.admitDispatch(store: store, phases: phase)
                    try staleFence.authorize(host, panel: panel, primary: primary, target: target)
                })
        }
        // A changed visible model refuses the pending first POST, not the stored tool owner of
        // a legitimately admitted background attempt. This predicate alone authorizes no tool.
        #expect(panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: prepared.capturedToolRoot,
            isProjectless: projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        let rows = try state.databaseBridge.db.readOrdinaryStoredHistory(owner: predecessor.owner,
            expectedStorage: predecessor.storage, includeOrdinaryWireLedger: true)
        #expect(rows.entries.map(\.record.content) == [prompt, ""])
        #expect(rows.recordedTurns.isEmpty)
    }

    /// The actual engine, immutable prepared H05 input, existing request-start observer
    /// and terminal body writer, against a deliberately synthetic no-network transport.
    @MainActor
    private func verifyGenuineContinuation(panel: ChatPanelView, state: AppState, store: MessageStore,
        prepared: DirectSendPreparationResult, bound: PreparedOrdinaryDirectHistory, prompt: String,
        host: OrdinaryTaskGuidanceHostInput, primary: RotationTarget, turn: TurnPhaseCenter.Turn,
        ordinaryStackStale: Bool) async throws {
        let phases = state.environment.turnPhases
        let session = try #require(turn.sessionID)
        let previousID = try #require(prepared.appendedUserMessageID)
        let candidate = ChatCompletionCandidate()
        let fence = OrdinaryTaskGuidanceDispatchFence()
        let explicitStage = host.provisional.plan.receipt.stageContext.stage == .requirements
        let answer = explicitStage ? "Synthetic completed requirements document" : "Synthetic completed engineering answer"
        let nextText: String
        if !explicitStage {
            nextText = "continue"
        } else {
            switch prompt {
            case "Создай новый SaaS": nextText = "Подготовь техническое задание"
            case "ช่วยสร้างSaaSใหม่": nextText = "จัดทำข้อกำหนดทางเทคนิค"
            default: nextText = "Prepare the technical specification"
            }
        }
        let fake = LineageFixtureTransport(answer: answer) { request in
            #expect(request.messages == bound.messages)
            try bound.admitDispatch(store: store, phases: phases)
            try fence.authorize(host, panel: panel, primary: primary, target: primary)
        }
        try await ChatCompletionCandidate.$current.withValue(candidate) {
            let completion = try await DirectTurnService.run(messages: bound.messages, model: primary.model,
                transport: fake, sessionID: session, phases: phases, turn: turn, historyCapture: bound.capture) { event in
                await MainActor.run {
                    if case .requestStarted = event {
                        fence.observeRequestStarted(turn: turn, phases: phases, prepared: bound, store: store)
                        candidate.observeDispatchedGuidance(plan: host.provisional.plan, prepared: bound,
                            turn: turn, phases: phases, store: store)
                    }
                    if case .finished = event { return }
                    _ = phases.receive(event, for: turn)
                }
            }
            try #require(completion == .finalAnswer)
            try #require(panel.commitOpenAIDirectReply(for: turn, terminal: .finished) {
                $0.content = answer
                $0.isFinished = true
                $0.setStreaming(false)
            })
            panel.clearOpenAIDirectPresentation(for: turn)
            panel.recordCompletion(turn)
        }
        store.unbindOrdinaryWirePresentation(bound.binding)
        let persisted = try #require(await panel.persistOrdinaryCompletionLineage(candidate))
        #expect(persisted.plan.rootTaskID == persisted.plan.taskID && persisted.plan.previous == nil)
        #expect(persisted.originalUserID == Data(previousID.utf8))
        let capturedStack = host.provisional.authored.pending.scope.stackEvidence
        #expect(persisted.stackEvidenceSHA256 == capturedStack?.manifestIdentitySHA256)
        #expect(persisted.plan.verifiedStack == capturedStack?.verifiedStack)
        #expect(store.messages(in: session).first(where: { $0.id == previousID })?.sendInfo?.taskGuidanceLineage == persisted)
        let priorChat = try #require(state.selectedSession)
        let foreign = try #require(state.sessions.first { $0.id != session })
        state.selectedSession = foreign
        store.currentSessionID = foreign.id
        let rawOtherScope = try panel.captureSettledOrdinaryPredecessor(sessionID: foreign.id)
        let otherScope = try #require(rawOtherScope)
        let otherCapture = try #require(panel.captureComposerTaskGuidance(predecessor: otherScope,
            prompt: nextText, files: [], images: []))
        let other = try #require(await panel.prepareDirectSendTurn(text: nextText, files: [], images: [],
            agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil,
            explicitSessionID: foreign.id, capturedPredecessor: otherScope, composerGuidance: otherCapture))
        #expect(other.composerGuidance?.priorLineage == nil)

        state.selectedSession = priorChat
        store.currentSessionID = session
        let rawCurrentScope = try panel.captureSettledOrdinaryPredecessor(sessionID: session)
        let current = try #require(rawCurrentScope)
        if ordinaryStackStale {
            try #require(capturedStack?.verifiedStack == "Swift" && !explicitStage)
            let manifest = URL(fileURLWithPath: current.owner.storedDirectory).appendingPathComponent("Package.swift")
            try Data("// swift-tools-version: 6.1\nimport PackageDescription\n".utf8).write(to: manifest)
        }
        let newText = nextText
        let newCapture = try #require(panel.captureComposerTaskGuidance(predecessor: current,
            prompt: newText, files: [], images: []))
        let next = try #require(await panel.prepareDirectSendTurn(text: newText, files: [], images: [],
            agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil,
            explicitSessionID: session, capturedPredecessor: current, composerGuidance: newCapture))
        let provisional = try #require(next.composerGuidance)
        let freshID = try #require(next.appendedUserMessageID)
        #expect(freshID == newCapture.userID && freshID != previousID)
        if ordinaryStackStale {
            let changed = try #require(provisional.authored.pending.scope.stackEvidence)
            #expect(changed.verifiedStack == "Swift")
            #expect(changed.manifestIdentitySHA256 != persisted.stackEvidenceSHA256)
            #expect(provisional.priorLineage == nil && provisional.continuationLegacySubject == nil)
            #expect(provisional.plan.receipt.recommendation.source == .neutralFallback)
            #expect(provisional.plan.receipt.recommendation.recommendedProfile == .conversation)
            try await verifyLegacyStackContinuation(panel: panel, state: state, store: store, prepared: next,
                predecessor: current, oldPrompt: prompt, oldAnswer: answer, newPrompt: newText)
            #expect(store.messages(in: session).first(where: { $0.id == previousID })?.sendInfo?.taskGuidanceLineage == persisted)
            #expect(store.messages(in: session).first(where: { $0.id == freshID })?.sendInfo?.taskGuidanceLineage == nil)
            return
        }
        #expect(provisional.priorLineage == persisted && provisional.continuationLegacySubject == prompt)
        #expect(provisional.authored.pending.scope.stackEvidence?.manifestIdentitySHA256 == persisted.stackEvidenceSHA256)
        #expect(provisional.plan.receipt.recommendation.catalogHint?.verifiedStack == persisted.plan.verifiedStack)
        #expect(provisional.plan.receipt.taskOwner.taskID.uuidString == freshID)
        #expect(provisional.plan.receipt.recommendation.source == (explicitStage ? .explicitChoice : .continuationReceipt))
        #expect(provisional.plan.receipt.recommendation.recommendedProfile == TaskGuidanceProfile(rawValue: persisted.plan.profileRaw))
        if explicitStage {
            #expect(provisional.plan.receipt.explicitStageTransition == .requirementsToTechnicalSpecification)
            #expect(provisional.plan.receipt.stageContext.stage == .technicalSpecification)
            #expect(provisional.plan.receipt.selectedCards == [.technicalSpecification])
            #expect(next.agentMode == .plan)
        } else {
            #expect(provisional.plan.receipt.explicitStageTransition == nil)
            #expect(provisional.plan.receipt.stageContext == persisted.plan.stageContext)
        }
        let evidence = try #require(TaskGuidanceLineagePlanEvidence(plan: provisional.plan, continuing: persisted))
        #expect(evidence.rootTaskID == persisted.plan.rootTaskID && evidence.taskID != evidence.rootTaskID)
        let nextPrimary = try #require(next.capturedRoute.primary)
        let nextInstruction = TurnDelivery.build(route: next.capturedRoute.route, userRules: "",
            projectRoot: next.capturedToolRoot, isProject: true, agentMode: next.agentMode,
            homeDirectory: state.registryHomeDirectory, message: newText,
            previousRequest: provisional.continuationLegacySubject, archive: .disabled,
            contextMode: .normal, capturedMCPBindings: next.capturedMCPBindingsForDirectTurn([]),
            verifiedStageTransition: provisional.plan.receipt.explicitStageTransition)
        let nextContext = SendContextPreparationLogic.prepare(message: newText, records: [],
            projectPath: next.capturedProjectRoot, isEnabled: false)
        let zone = try #require(TimeZone(secondsFromGMT: 0))
        let nextHost = try #require(panel.makeOrdinaryTaskGuidanceHost(prepared: next, prompt: newText,
            preparation: nextContext, instruction: nextInstruction, initialPlainComposer: true,
            capturedDate: Date(timeIntervalSince1970: 0), timeZone: zone, finishReport: { _, _ in nil }))
        let newTurn = state.beginGeneration(sessionID: session, assistantID: next.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(newTurn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: newTurn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        guard case .ordinary(let admission) = next.directHistoryAdmission(rawText: newText, warning: nil) else {
            Issue.record("Genuine successor must use ordinary history"); return
        }
        let schemas = nextInstruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: nextPrimary.model, providerID: nextPrimary.providerID,
            providers: state.serverProviders, customProviders: state.customProviders))
        let parts = MessagePartsBuilder.build(text: newText, files: [], images: []).compactMap(\.openAICompatible)
        let successor = try await OrdinaryDirectHistorySendService.prepare(admission, turn: newTurn,
            modelText: newText, directParts: parts, system: nextInstruction.text,
            dialect: schemas == nil ? .text : .native, bridge: state.databaseBridge, store: store, phases: phases,
            expectedScope: current, resolveGuidance: { snapshot in
                try nextHost.resolve(panel: panel, primary: nextPrimary, snapshot: snapshot, turn: newTurn,
                                     phases: phases, instruction: nextInstruction, nativeTools: schemas)
            })
        defer { store.unbindOrdinaryWirePresentation(successor.binding) }
        #expect(successor.taskGuidance?.priorLineage == persisted)
        #expect(successor.taskGuidance?.bound.pending.scope.stackEvidence?.manifestIdentitySHA256 == persisted.stackEvidenceSHA256)
        if explicitStage {
            #expect(successor.taskGuidance?.guidance.selectedCards == [.technicalSpecification])
            #expect(successor.systemPrompt.contains("Turn each approved requirement into a technical specification"))
            #expect(successor.taskGuidance?.instruction.contract.tools.allSatisfy {
                PlanModeToolPolicy.advertises($0, mode: .plan)
            } == true)
        }
        #expect(successor.messages.map(\.role) == ["system", "user", "assistant", "user"])
        #expect(successor.messages.dropFirst().map(\.content) == [prompt, answer, newText])
        let nextFence = OrdinaryTaskGuidanceDispatchFence()
        try nextFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
        store.update(id: previousID, in: session) { $0.content = "Edited prior synthetic request" }
        #expect(throws: DirectRouteInvalidated.self) {
            try nextFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
        }
        store.update(id: previousID, in: session) { $0.content = prompt }
        // This exact live fence must not revive even if a later write restores bytes.
        #expect(throws: DirectRouteInvalidated.self) {
            try nextFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
        }

        // A new test-local engine delivers its actual synthetic requestStarted event.
        // The same admission gate must then recheck persisted lineage for a subsequent
        // authorization, not treat the first start as permission for stale later POSTs.
        let startedFence = OrdinaryTaskGuidanceDispatchFence()
        let starts = Mutex(0)
        let successorAnswer = "Synthetic successor final answer"
        let successorTransport = LineageFixtureTransport(answer: successorAnswer) { _ in
            try successor.admitDispatch(store: store, phases: phases)
            try startedFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
        }
        let completion = try await DirectTurnService.run(messages: successor.messages, model: nextPrimary.model,
            transport: successorTransport, sessionID: session, phases: phases, turn: newTurn,
            historyCapture: successor.capture) { event in
            await MainActor.run {
                if case .requestStarted = event {
                    startedFence.observeRequestStarted(turn: newTurn, phases: phases, prepared: successor, store: store)
                    starts.withLock { $0 += 1 }
                    #expect(throws: Never.self) {
                        try startedFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
                    }
                    store.update(id: previousID, in: session) { $0.content = "Changed during synthetic request" }
                    #expect(throws: DirectRouteInvalidated.self) {
                        try startedFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
                    }
                    store.update(id: previousID, in: session) { $0.content = prompt }
                    #expect(throws: DirectRouteInvalidated.self) {
                        try startedFence.authorize(nextHost, panel: panel, primary: nextPrimary, target: nextPrimary)
                    }
                }
                if case .finished = event { return }
                _ = phases.receive(event, for: newTurn)
            }
        }
        #expect(starts.withLock { $0 } == 1)
        try #require(completion == .finalAnswer)
        try #require(panel.commitOpenAIDirectReply(for: newTurn, terminal: .finished) {
            $0.content = successorAnswer
            $0.isFinished = true
            $0.setStreaming(false)
        })
        panel.clearOpenAIDirectPresentation(for: newTurn)
    }

    /// Actual ordinary legacy path after a same-family manifest change.
    /// A stale advisory receipt cannot block or rewrite the full H05 exchange.
    @MainActor
    private func verifyLegacyStackContinuation(panel: ChatPanelView, state: AppState, store: MessageStore,
        prepared: DirectSendPreparationResult, predecessor: OrdinaryStoredHistoryScope,
        oldPrompt: String, oldAnswer: String, newPrompt: String) async throws {
        let primary = try #require(prepared.capturedRoute.primary)
        let session = try #require(prepared.sendSessionID)
        let legacy = TurnDelivery.build(route: prepared.capturedRoute.route, userRules: "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode,
            homeDirectory: state.registryHomeDirectory, message: newPrompt, previousRequest: oldPrompt,
            archive: .disabled, contextMode: .normal, capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        let context = SendContextPreparationLogic.prepare(message: newPrompt, records: [],
            projectPath: prepared.capturedProjectRoot, isEnabled: false)
        let zone = try #require(TimeZone(secondsFromGMT: 0))
        #expect(panel.makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: newPrompt,
            preparation: context, instruction: legacy, initialPlainComposer: true,
            capturedDate: Date(timeIntervalSince1970: 0), timeZone: zone, finishReport: { _, _ in nil }) == nil)
        let phases = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: session, assistantID: prepared.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        guard case .ordinary(let admission) = prepared.directHistoryAdmission(rawText: newPrompt, warning: nil) else {
            Issue.record("Stale stack must preserve the ordinary history admission")
            return
        }
        let schema = legacy.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(modelID: primary.model,
            providerID: primary.providerID, providers: state.serverProviders, customProviders: state.customProviders))
        let parts = MessagePartsBuilder.build(text: newPrompt, files: [], images: []).compactMap(\.openAICompatible)
        let next = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn, modelText: newPrompt,
            directParts: parts, system: legacy.text, dialect: schema == nil ? .text : .native,
            bridge: state.databaseBridge, store: store, phases: phases, expectedScope: predecessor)
        defer { store.unbindOrdinaryWirePresentation(next.binding) }
        #expect(next.taskGuidance == nil && next.systemPrompt == legacy.text)
        #expect(next.messages.map(\.role) == ["system", "user", "assistant", "user"])
        #expect(next.messages.dropFirst().map(\.content) == [oldPrompt, oldAnswer, newPrompt])
        let answer = "Synthetic ordinary answer after manifest change"
        let fake = LineageFixtureTransport(answer: answer) { request in
            #expect(request.messages == next.messages)
            try next.admitDispatch(store: store, phases: phases)
        }
        let completion = try await DirectTurnService.run(messages: next.messages, model: primary.model,
            transport: fake, sessionID: session, phases: phases, turn: turn, historyCapture: next.capture) { event in
                await MainActor.run {
                    if case .finished = event { return }
                    _ = phases.receive(event, for: turn)
                }
            }
        try #require(completion == .finalAnswer)
        try #require(panel.commitOpenAIDirectReply(for: turn, terminal: .finished) {
            $0.content = answer
            $0.isFinished = true
            $0.setStreaming(false)
        })
        panel.clearOpenAIDirectPresentation(for: turn)
    }

    private struct LineageFixtureTransport: ChatTransport {
        let answer: String
        let authorize: @MainActor @Sendable (TurnRequest) throws -> Void

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            try await authorize(request)
            return AsyncThrowingStream { out in
                out.yield(.requestStarted)
                out.yield(.text(answer))
                out.yield(.finish(reason: "stop"))
                out.finish()
            }
        }
    }

    /// - Input: the mounted final host and current phase, before any physical start.
    /// - Output: earlier authorization can never grant the changed model's request.
    /// - What: use the actual R3 fence without faking a provider request-start event.
    /// - Dependencies: H05 owner admission and current mounted route capture.
    private func verifyPendingHostFence(_ host: OrdinaryTaskGuidanceHostInput, primary: RotationTarget,
                                        panel: ChatPanelView, state: AppState, store: MessageStore,
                                        bound: PreparedOrdinaryDirectHistory) throws {
        let phases = state.environment.turnPhases
        let fence = OrdinaryTaskGuidanceDispatchFence()
        try bound.admitDispatch(store: store, phases: phases)
        try fence.authorize(host, panel: panel, primary: primary, target: primary)
        state.selectedModel = "guidance-synthetic-second"
        try bound.admitDispatch(store: store, phases: phases)
        #expect(host.currentScope(panel: panel, primary: primary) == nil)
        #expect(throws: DirectRouteInvalidated.self) {
            try fence.authorize(host, panel: panel, primary: primary, target: primary)
        }
    }
}
#endif
