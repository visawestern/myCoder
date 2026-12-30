#if DEBUG
import Foundation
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
                                 languageScenario: CanonicalGuidanceLanguageScenario? = nil) async throws {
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
        let checksPhysical = !projectless && (expectedProfile == .brainstorm || languageScenario != nil)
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
