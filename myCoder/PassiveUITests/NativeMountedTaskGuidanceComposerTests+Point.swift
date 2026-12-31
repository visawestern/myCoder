#if DEBUG
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

extension NativeMountedTaskGuidanceComposerTests {
    /// Actual point compiler, ordered material receipt and real stored assistant shell.
    /// Actual session-local fake POST only; no live provider or engine response delivery.
    func verifyPointBoundHost(panel: ChatPanelView, state: AppState, store: MessageStore,
                                      prepared: DirectSendPreparationResult, prompt: String,
                                      expectedProfile: TaskGuidanceProfile,
                                      languageScenario: CanonicalGuidanceLanguageScenario? = nil,
                                      pointStackStale: Bool = false,
                                      approvalAuthorityStopDuring: Bool? = nil, browserWire: BrowserApprovalFixture? = nil) async throws {
        let primary = try #require(prepared.capturedRoute.primary)
        let predecessor = try #require(prepared.ordinaryPredecessorScope)
        let session = try #require(prepared.sendSessionID)
        let human = try #require(prepared.appendedUserMessageID)
        let legacy = TurnDelivery.build(route: prepared.capturedRoute.route,
            userRules: prepared.capturedParameters.systemPrompt ?? "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode,
            homeDirectory: state.registryHomeDirectory, message: prompt, archive: .disabled,
            contextMode: prepared.collectionMode, capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        #expect(PointTaskGuidancePreflight.supportsStoredOwner(predecessor.owner))
        let timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let preflight = try #require(panel.makePointTaskGuidancePreflight(prepared: prepared, prompt: prompt,
            instruction: legacy, initialPlainComposer: true, capturedDate: Date(timeIntervalSince1970: 0),
            timeZone: timeZone))
        let actual = preflight.instruction
        #expect(actual.text.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(preflight.provisional.plan.receipt.recommendation.recommendedProfile == expectedProfile)
        let ownedStack = preflight.provisional.authored.pending.scope.stackEvidence
        if let ownedStack {
            #expect(ownedStack.verifiedStack == "Swift")
            #expect(preflight.provisional.plan.receipt.recommendation.catalogHint?.verifiedStack == ownedStack.verifiedStack)
            #expect(preflight.provisional.authored.pending.scope.stackEvidence == prepared.composerGuidance?.authored.pending.scope.stackEvidence)
            #expect(actual.contract.matchesCapturedExecutionSnapshot(legacy.contract))
        }
        if browserWire != nil {
            #expect(expectedProfile == .research)
            #expect(actual.text.contains("Investigate the actual question. Prefer relevant authoritative evidence; "
                + "distinguish verified facts, inference and gaps. Compare relevant alternatives."))
            #expect(!actual.text.contains(TurnDelivery.projectWorkflow))
            #expect(!actual.text.contains("TDD"))
        } else if expectedProfile == .brainstorm { #expect(!actual.text.contains("TDD")) }
        else { #expect(actual.text.contains(TurnDelivery.projectWorkflow)) }
        if prepared.agentMode == .build && expectedProfile.isExecutionOriented {
            #expect(actual.text.contains("≥95% measured line coverage of each changed module"))
            #expect(actual.text.contains("changed executable-line coverage separately"))
            #expect(actual.blocks.filter { $0.title == "engineering-coverage-measurement" }.count == 1)
        } else {
            #expect(!actual.blocks.contains { $0.title == "engineering-coverage-measurement" })
        }
        let records: [FileIndexRecord]
        if let languageScenario {
            #expect(state.appLanguage == languageScenario.uiLanguage)
            records = [try languageScenario.sourceRecord(in: prepared.capturedProjectRoot)]
        } else if ownedStack != nil {
            let currentRecords = try state.databaseBridge.db.readTaskGuidanceOwnedStackManifestRecords(scope: predecessor)
            records = try #require(currentRecords)
        } else { records = [] }
        // Use the exact same language policy as production guided DirectSend.
        #expect(preflight.wireLanguage == .english)
        let compiled = SendContextPreparationLogic.prepare(message: prompt, records: records,
            projectPath: prepared.capturedProjectRoot, isEnabled: true,
            isPlanMode: languageScenario != nil && prepared.agentMode == .plan, systemPrompt: actual.text,
            hasTaskInstructions: languageScenario != nil, toolNames: languageScenario == nil ? nil : actual.contract.names,
            skillsDirectory: languageScenario == nil ? nil : state.registryHomeDirectory.appendingPathComponent("skills"),
            graphRead: languageScenario == nil && ownedStack == nil ? .maintenance
                : .owned(database: state.databaseBridge.db, scope: predecessor),
            language: preflight.wireLanguage)
        let ordered = await PointMaterialPreparation.prepare(compiled, previous: [])
        let context = ordered.preparation
        let pack = try #require(context.pack)
        #expect(pack.systemPrompt == actual.text && context.onlyCurrentRequest)
        #expect(pack.sections.filter { $0.title == "Запрос" }.first?.body.utf8.elementsEqual(prompt.utf8) == true)
        let parts = SendContextPreparationLogic.contextParts(context)
        try #require(parts.count == 1)
        let now = Date()
        let snapshot = PointRequestSnapshot(requestID: prepared.messageID, userID: human,
            assistantID: prepared.assistantID, mode: prepared.collectionMode, recordedAt: now,
            sessionID: session, projectRoot: prepared.capturedProjectRoot, prompt: prompt,
            materials: ordered.materials, sources: [], omitted: pack.manifest.dropped.count)
        store.update(id: human, in: session) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: []) + parts
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
            row.sendInfo?.recordedContextCollection = .init(mode: prepared.collectionMode,
                enteredPointCollection: true, observedAt: now)
            row.sendInfo?.pointRequest = snapshot
        }
        let notice = context.warning.map(TurnNoticeBuilder.warningNotice)
        if let notice { store.append(notice, to: session) }
        let turn = state.beginGeneration(sessionID: session, assistantID: prepared.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        let input = try #require(preflight.bindCompilation(preparation: context, snapshot: snapshot,
            rawPrompt: prompt, modelText: context.modelText, parts: parts, knownNotice: notice, report: nil,
            panel: panel, turn: turn))
        let stored = try state.databaseBridge.db.readTaskGuidancePointStored(owner: predecessor.owner,
            expectedStorage: predecessor.storage, expected: input.expected)
        #expect(preflight.provisional.authored.matchesPointStored(stored))
        #expect(input.assistantRowID == stored.assistantRowID && input.attemptID == turn.ordinaryWireAttemptID)
        if let browserWire {
            try await browserWire.run(panel: panel, state: state, store: store, prepared: prepared,
                input: input, predecessor: predecessor, turn: turn, context: context)
            return
        }
        if let approvalAuthorityStopDuring {
            try await verifyOwnedOrchestratorAuthority(panel: panel, state: state, store: store,
                prepared: prepared, input: input, predecessor: predecessor, turn: turn,
                stopDuringAssessment: approvalAuthorityStopDuring)
            return
        }
        let wire = ChatHistoryBuilder.messages(systemPrompt: actual.text, priorTurns: [],
            userText: context.modelText, parts: MessagePartsBuilder.build(text: context.modelText, files: [], images: []))
        #expect(wire.map(\.role) == ["system", "user"])
        #expect(wire.last?.content.utf8.elementsEqual(context.modelText.utf8) == true)
        if pointStackStale {
            try #require(ownedStack != nil)
            // This parameterized fixture has never attempted a physical POST.
            try await verifyChangedStackRefusesPointDispatch(preflight: preflight, input: input, panel: panel,
                state: state, primary: primary, turn: turn, wire: wire, context: context)
            panel.retireUnsentPointGuidance(turn, input: input)
            try verifyRetiredPointShell(state: state, store: store, turn: turn, persisted: true)
            return
        }
        let fence = PointTaskGuidanceDispatchFence()
        try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
            instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        let checksPhysical = expectedProfile == .brainstorm || expectedProfile.isExecutionOriented || languageScenario != nil
        if checksPhysical {
            let saved = try #require(store.messages(in: session).first { $0.id == human })
            let savedAudit = try #require(MessageContextSheetLogic.compiledContext(in: saved.parts))
            #expect(Data(MessageContextSheetLogic.content(for: saved).text.utf8)
                == Data(savedAudit.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
            let canonical = try languageScenario?.expectation(plan: preflight.provisional.plan,
                mode: prepared.agentMode, projectRoot: prepared.capturedProjectRoot, point: true)
            let physicalFence = PointTaskGuidanceDispatchFence()
            try await MountedGuidancePhysicalEvidence.accepted(target: primary, messages: wire,
                tools: preflight.nativeTools, preparation: context, rawPrompt: prompt, savedAudit: savedAudit,
                canonical: canonical, defaults: state.defaults, authorize: { target in
                    let local = LocalProviderLogic.load(defaults: state.defaults)
                    try DirectRequestDispatch.validate(primary, custom: state.customProviders, local: local)
                    try DirectRequestDispatch.validate(target, custom: state.customProviders, local: local)
                    try physicalFence.authorize(input, panel: panel, turn: turn, primary: primary, target: target,
                        instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
                })
        }
        #expect(store.streamingSessionIDs.contains(session))
        if ownedStack != nil { return }
        store.update(id: human, in: session) { $0.parts.append(.text("foreign compiled part")) }
        #expect(throws: DirectRouteInvalidated.self) {
            try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
                instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        }
        if checksPhysical {
            let foreignFence = PointTaskGuidanceDispatchFence()
            try await MountedGuidancePhysicalEvidence.denied(target: primary, messages: wire,
                tools: preflight.nativeTools, defaults: state.defaults, authorize: { target in
                    let local = LocalProviderLogic.load(defaults: state.defaults)
                    try DirectRequestDispatch.validate(primary, custom: state.customProviders, local: local)
                    try DirectRequestDispatch.validate(target, custom: state.customProviders, local: local)
                    try foreignFence.authorize(input, panel: panel, turn: turn, primary: primary, target: target,
                        instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
                })
        }
        if prepared.collectionMode == .pointContext {
            // Altered persisted human proof: only exact local shell may be retired.
            panel.retireUnsentPointGuidance(turn, input: input)
            try verifyRetiredPointShell(state: state, store: store, turn: turn, persisted: false)
            return
        }
        store.update(id: human, in: session) { $0.parts = MessagePartsBuilder.displayParts(text: prompt, images: []) + parts }
        try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
            instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        state.selectedModel = "guidance-synthetic-second"
        #expect(throws: DirectRouteInvalidated.self) {
            try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
                instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        }
        // Changed picker, unchanged exact persisted owner: this refusal can safely commit that shell.
        panel.retireUnsentPointGuidance(turn, input: input)
        try verifyRetiredPointShell(state: state, store: store, turn: turn, persisted: true)
    }

    /// Same owner, same stack family, different live manifest bytes: neither
    /// the prepared compiler nor a fresh first-POST fence may reuse the guidance.
    private func verifyChangedStackRefusesPointDispatch(preflight: PointTaskGuidancePreflight,
        input: PointTaskGuidanceDispatchInput, panel: ChatPanelView, state: AppState, primary: RotationTarget,
        turn: TurnPhaseCenter.Turn, wire: [DirectChatMessage], context: SendContextPreparation) async throws {
        let manifest = URL(fileURLWithPath: preflight.predecessor.owner.storedDirectory).appendingPathComponent("Package.swift")
        try Data("// swift-tools-version: 6.1\nimport PackageDescription\n".utf8).write(to: manifest)
        let changed = try #require(panel.composerTaskGuidanceScope(predecessor: preflight.predecessor,
            taskID: preflight.provisional.authored.pending.scope.owner.taskID, prompt: preflight.rawPrompt))
        #expect(changed.verifiedStackLabel == "Swift")
        #expect(changed.stackEvidence?.manifestIdentitySHA256 != preflight.provisional.authored.pending.scope.stackEvidence?.manifestIdentitySHA256)
        #expect(!preflight.current(panel: panel))
        let fence = PointTaskGuidanceDispatchFence()
        try await MountedGuidancePhysicalEvidence.denied(target: primary, messages: wire,
            tools: preflight.nativeTools, defaults: state.defaults, authorize: { target in
                let local = LocalProviderLogic.load(defaults: state.defaults)
                try DirectRequestDispatch.validate(primary, custom: state.customProviders, local: local)
                try DirectRequestDispatch.validate(target, custom: state.customProviders, local: local)
                try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: target,
                    instruction: preflight.instruction, nativeTools: preflight.nativeTools, modelText: context.modelText)
            })
    }

    private func verifyRetiredPointShell(state: AppState, store: MessageStore, turn: TurnPhaseCenter.Turn,
                                         persisted: Bool) throws {
        let session = try #require(turn.sessionID)
        let assistant = try #require(turn.assistantID)
        let row = try #require(store.messages(in: session).first { $0.id == assistant })
        #expect(!row.isStreaming && row.isFinished && !row.content.isEmpty)
        #expect(!store.streamingSessionIDs.contains(session))
        if case .failed = state.environment.turnPhases.phase(for: session) {} else {
            Issue.record("Unsent guided shell must end only its original failed phase")
        }
        let saved = try #require(state.databaseBridge.db.getMessagesBySession(sessionId: session)
            .first { $0.id == assistant })
        #expect(saved.isFinished == persisted)
        if persisted { #expect(saved.content == row.content) }
        else { #expect(saved.content.isEmpty) }
    }
}
#endif
