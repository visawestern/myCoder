import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Initial point/orchestrator guidance, frozen before context compilation and
/// checked again against the actual persisted compiled human and active shell.
@MainActor
package struct PointTaskGuidancePreflight {
    let provisional: ComposerTaskGuidanceCapture.Prepared
    let predecessor: OrdinaryStoredHistoryScope
    let rawPrompt: String
    let instruction: TurnDelivery.Instruction
    let nativeTools: [ToolSchema]?

    /// A positively bound guided request always renders model context headers in English.
    var wireLanguage: AppLanguage { .english }

    /// - Input: actual saved history owner.
    /// - Output: true for the owner shape representable by the point-request persistence contract.
    /// - What: exclude other valid GA1 owners before changing the compiler system.
    /// - Dependencies: exact project key == directory (including standalone sentinel).
    static func supportsStoredOwner(_ owner: OrdinaryStoredHistoryOwner) -> Bool {
        !owner.storedDirectory.isEmpty
            && owner.storedProjectID.utf8.elementsEqual(owner.storedDirectory.utf8)
    }

    /// - Input: captured context mode and exact original authored prompt.
    /// - Output: whether this initial request is eligible for point-specific guidance.
    /// - What: preserve explicit goals, continuation and original untrimmed requests on their existing path.
    /// - Dependencies: TaskHarnessCues and OrchestratorGoalLogic.
    static func supportsPrompt(mode: ContextMode, prompt: String) -> Bool {
        !TaskHarnessCues.isContinuation(prompt)
            && prompt.utf8.elementsEqual(prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            && !OrchestratorGoalLogic.shouldAutoCreate(mode: mode, hasActiveGoal: false, request: prompt)
    }

    /// - Input: actual candidate primary/physical route.
    /// - Output: whether endpoint, provider and model match the original captured identities.
    /// - What: deny moving guidance to a different route without granting dispatch.
    /// - Dependencies: TaskGuidanceOwnerReceipt.RouteIdentity.
    func permits(_ target: RotationTarget) -> Bool {
        TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(baseURL: target.baseURL,
            apiKey: nil, model: target.model), providerID: target.providerID, modelID: target.model)
            == provisional.authored.pending.scope.route
    }

    /// - Input: currently mounted chat panel and retained predecessor.
    /// - Output: true only while the initial saved owner is unchanged.
    /// - What: reobserve owner and disallow newly configured rotation before first dispatch.
    /// - Dependencies: composerTaskGuidanceScope.
    func current(panel: ChatPanelView) -> Bool {
        panel.appState.modelRoutingConfiguration.rotation.isEmpty
            && panel.composerTaskGuidanceScope(predecessor: predecessor,
                taskID: provisional.authored.pending.scope.owner.taskID, prompt: rawPrompt) == provisional.authored.pending.scope
    }

    /// - Input: original compiled preparation, persisted snapshot, visible audit and exact active shell.
    /// - Output: bound local dispatch input or nil if evidence no longer agrees.
    /// - What: preserve the original request and old compiled order; editorial data may only append if verified.
    /// - Dependencies: actual point snapshot, bounded Storage reader, active phase and authored receipt.
    func bindCompilation(preparation: SendContextPreparation, snapshot: PointRequestSnapshot?,
                         rawPrompt: String, assignment: String? = nil, modelText: String, parts: [MessagePartContent],
                         knownNotice: Message?, report: ContextAssemblyReport?,
                         panel: ChatPanelView, turn: TurnPhaseCenter.Turn) -> PointTaskGuidanceDispatchInput? {
        guard rawPrompt.utf8.elementsEqual(self.rawPrompt.utf8), preparation.onlyCurrentRequest, let snapshot,
              snapshot.mode == provisional.authored.pending.scope.contextMode,
              snapshot.belongs(to: predecessor.owner.sessionID,
                  projectRoot: predecessor.owner.storedDirectory == ChatSession.standaloneProjectKey
                      ? "" : predecessor.owner.storedDirectory,
                  userID: snapshot.userID, prompt: rawPrompt),
              Data(snapshot.userID.utf8) == provisional.authored.pending.human.rowID,
              modelText.utf8.starts(with: preparation.modelText.utf8) else { return nil }
        // The saved human row still owns the turn. Only the orchestrator may
        // substitute its own exact assignment in the provider request.
        let request = snapshot.mode == .orchestrator ? (assignment ?? rawPrompt) : rawPrompt
        if let pack = preparation.pack {
            let requests = pack.sections.filter { $0.title == ContextDeduplication.requestTitle }
            guard (pack.systemPrompt ?? "").utf8.elementsEqual(instruction.text.utf8),
                  requests.count == 1, requests[0].body.utf8.elementsEqual(request.utf8) else { return nil }
        } else if !preparation.modelText.utf8.elementsEqual(request.utf8) { return nil }
        if !modelText.utf8.elementsEqual(preparation.modelText.utf8) {
            guard snapshot.guides?.contains(where: {
                $0.status == .included && $0.preparedTextSHA256 == PointSkillRecommendationProjection.digest(modelText)
            }) == true else { return nil }
        }
        let audit = parts.compactMap { part -> String? in
            if case .compiledContext(let body) = part { return body }
            return nil
        }
        guard audit.count == parts.count, audit.count <= 1,
              (preparation.pack != nil) == (audit.count == 1) else { return nil }
        let expected = TaskGuidancePointExpected(request: snapshot, rawPrompt: rawPrompt,
            compiledContext: audit.first, contextSummary: SendContextPreparationLogic.summary(preparation),
            knownNotice: knownNotice, assistantReport: report)
        let scope = provisional.authored.pending.scope
        let phases = panel.appState.environment.turnPhases
        guard phases.isActive(turn), turn.sessionID?.utf8.elementsEqual(scope.storedOwner.sessionID.utf8) == true,
              turn.assistantID?.utf8.elementsEqual(snapshot.assistantID.utf8) == true,
              current(panel: panel), ObjectIdentifier(panel.appState.databaseBridge) == scope.bridge
        else { return nil }
        do {
            let observed = try panel.appState.databaseBridge.db.readTaskGuidancePointStored(owner: scope.storedOwner,
                expectedStorage: scope.storage, expected: expected)
            guard provisional.authored.matchesPointStored(observed), current(panel: panel), phases.isActive(turn)
            else { return nil }
            return .init(preflight: self, expected: expected, modelText: modelText,
                         stored: observed, attemptID: turn.ordinaryWireAttemptID)
        } catch { return nil }
    }

    /// - Input: actual final system instruction and advertised native schema array.
    /// - Output: true only for the same frozen UTF-8 text, tool names and encoded schemas.
    /// - What: never claim a changed interface still represents the captured guidance.
    /// - Dependencies: JSONValue exact encoding.
    func matchesWire(instruction current: TurnDelivery.Instruction, schemas: [ToolSchema]?) -> Bool {
        guard current.text.utf8.elementsEqual(instruction.text.utf8),
              current.contract.matchesCapturedExecutionSnapshot(instruction.contract)
        else { return false }
        do {
            return try schemas.map { try JSONValue.array($0.map(\.json)).encoded() }
                == nativeTools.map { try JSONValue.array($0.map(\.json)).encoded() }
        } catch { return false }
    }
}

@MainActor
package struct PointTaskGuidanceDispatchInput {
    let preflight: PointTaskGuidancePreflight
    let expected: TaskGuidancePointExpected
    let modelText: String
    let stored: TaskGuidancePointStoredObservation
    var assistantRowID: Int64 { stored.assistantRowID }
    let attemptID: UUID
}

/// First actual POST requires exact persisted evidence; later real tool rounds
/// retain that original frozen instruction and existing stored owner checks.
@MainActor
final class PointTaskGuidanceDispatchFence {
    private var admitted = false
    private(set) var physicallyStarted = false

    /// - Input: actual physical candidate, frozen instruction/body and exact active turn.
    /// - Output: no value or local denial.
    /// - What: recheck current owner and persisted shell until actual first POST; retain established background scope.
    /// - Dependencies: phase nonce, bounded point Storage reader and preflight route/wire checks.
    func authorize(_ input: PointTaskGuidanceDispatchInput, panel: ChatPanelView, turn: TurnPhaseCenter.Turn,
                   primary: RotationTarget, target: RotationTarget, instruction: TurnDelivery.Instruction,
                   nativeTools: [ToolSchema]?, modelText: String) throws {
        let preflight = input.preflight
        let scope = preflight.provisional.authored.pending.scope
        let bridge = panel.appState.databaseBridge
        let phases = panel.appState.environment.turnPhases
        guard phases.isActive(turn), !Task.isCancelled, ObjectIdentifier(bridge) == scope.bridge,
              turn.ordinaryWireAttemptID == input.attemptID,
              turn.assistantID?.utf8.elementsEqual(input.expected.request.assistantID.utf8) == true,
              turn.sessionID?.utf8.elementsEqual(scope.storedOwner.sessionID.utf8) == true,
              preflight.permits(primary), preflight.permits(target),
              preflight.matchesWire(instruction: instruction, schemas: nativeTools),
              input.modelText.utf8.elementsEqual(modelText.utf8)
        else { throw DirectRouteInvalidated() }
        if physicallyStarted { return }
        admitted = false
        guard preflight.current(panel: panel) else { throw DirectRouteInvalidated() }
        do {
            let observed = try bridge.db.readTaskGuidancePointStored(owner: scope.storedOwner,
                expectedStorage: scope.storage, expected: input.expected)
            guard preflight.provisional.authored.matchesPointStored(observed),
                  observed == input.stored, preflight.current(panel: panel)
            else { throw DirectRouteInvalidated() }
        } catch { throw DirectRouteInvalidated() }
        admitted = true
    }

    /// - Input: actual provider request-start event's turn and phase center.
    /// - Output: no value; retains the local observed first-start flag only if admitted.
    /// - What: never treat preliminary authorization alone as physical dispatch.
    /// - Dependencies: active phase and this fence's admitted flag.
    func observeRequestStarted(turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) {
        if admitted, phases.isActive(turn) { physicallyStarted = true }
    }
}

extension ChatPanelView {
    /// - Input: the original active turn and optional exact persisted point input.
    /// - Output: terminal local refusal; persist only if the same empty shell still exists.
    /// - What: retire the unsent shell, never generically recreate a row in changed storage.
    /// - Dependencies: exact MessageStore shell, atomic Storage compare-and-set and phase center.
    @MainActor func retireUnsentPointGuidance(_ turn: TurnPhaseCenter.Turn, input: PointTaskGuidanceDispatchInput? = nil) {
        let phases = appState.environment.turnPhases
        guard phases.isActive(turn) else { return }
        let reason = OrdinaryHistoryFailureCopy.preparationUnavailable(appState.appLanguage)
        messageStore.retireUnsentPointAssistantShell(for: turn, phases: phases, reason: reason) {
            guard let input, input.attemptID == turn.ordinaryWireAttemptID,
                  turn.sessionID?.utf8.elementsEqual(input.stored.owner.sessionID.utf8) == true,
                  turn.assistantID?.utf8.elementsEqual(input.expected.request.assistantID.utf8) == true,
                  ObjectIdentifier(appState.databaseBridge) == input.preflight.provisional.authored.pending.scope.bridge,
                  (messageStore.dbBridge as? DatabaseBridge) === appState.databaseBridge else { return }
            // If stored evidence changed, retain the local failure only; never recreate a DB row.
            do { try appState.databaseBridge.db.retireTaskGuidancePointUnsent(input.stored,
                    expected: input.expected, reason: reason) }
            catch { return }
        }
        if phases.isActive(turn) { _ = phases.move(to: .failed(reason: reason), for: turn) }
        clearOpenAIDirectPresentation(for: turn)
    }

    /// - Input: original saved human capture, actual contract, environment and fixed primary route.
    /// - Output: final task-specific English system before point budgeting or nil for unsupported paths.
    /// - What: never change tool capabilities or the material compiler/order; supported
    ///   engineering keeps the captured project-specific policy.
    /// - Dependencies: TaskGuidanceSystemComposition, actual GA1 owner.
    @MainActor func makePointTaskGuidancePreflight(prepared: DirectSendPreparationResult, prompt: String,
        instruction: TurnDelivery.Instruction, initialPlainComposer: Bool, capturedDate: Date, timeZone: TimeZone)
        -> PointTaskGuidancePreflight? {
        guard initialPlainComposer, prepared.collectionMode != .normal,
              prepared.capturedRoutingMode == .single, appState.modelRoutingConfiguration.rotation.isEmpty,
              prepared.projectContinuationHandoff == nil,
              PointTaskGuidancePreflight.supportsPrompt(mode: prepared.collectionMode, prompt: prompt),
              prepared.priorAttachedFiles.isEmpty, prepared.sendSessionID != nil,
              appState.sessionGoal(forSession: prepared.sendSessionID) == nil,
              !instruction.contract.delegationUnavailable, let primary = prepared.capturedRoute.primary,
              let provisional = prepared.composerGuidance, let predecessor = prepared.ordinaryPredecessorScope,
              PointTaskGuidancePreflight.supportsStoredOwner(predecessor.owner),
              provisional.authored.pending.scope.contextMode == prepared.collectionMode,
              let current = composerTaskGuidanceScope(predecessor: predecessor,
                  taskID: provisional.authored.pending.scope.owner.taskID, prompt: prompt),
              current == provisional.authored.pending.scope, prepared.collectionRecordingOwner != nil
        else { return nil }
        let root = prepared.capturedProjectRoot
        let environment: TaskGuidanceSystemComposition.Environment
        let projectPolicy: TaskGuidanceProjectEngineeringPolicy?
        if root.isEmpty {
            projectPolicy = nil
            guard current.owner.projectRoot == nil, instruction.directProjectEnvironment == nil else { return nil }
            environment = .init(workingDirectory: nil, isGitRepository: false, capturedDate: capturedDate, timeZone: timeZone)
        } else {
            projectPolicy = TaskGuidanceProjectEngineeringPolicy.capture(plan: provisional.plan,
                prompt: prompt, existing: instruction)
            guard ProjectTaskGuidanceAdmission.permits(provisional.plan.receipt.recommendation,
                                                        legacyDecision: instruction.decision, originalPrompt: prompt) || projectPolicy != nil,
                  let observed = instruction.directProjectEnvironment,
                  observed.workingDirectory.utf8.elementsEqual(root.utf8),
                  prepared.capturedToolRoot.utf8.elementsEqual(root.utf8),
                  predecessor.owner.storedDirectory.utf8.elementsEqual(root.utf8),
                  current.owner.projectRoot == Data(root.utf8) else { return nil }
            environment = .init(workingDirectory: root, isGitRepository: observed.isGitRepository,
                                capturedDate: capturedDate, timeZone: timeZone)
        }
        let schemas = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: primary.model, providerID: primary.providerID,
            providers: appState.serverProviders, customProviders: appState.customProviders))
        let interface: TaskGuidanceSystemComposition.ToolInterface = schemas != nil
            ? .native : (instruction.contract.names.isEmpty ? .textOnly : .emulated)
        do {
            let composed = try TaskGuidanceSystemComposition.compose(guidance: provisional.plan,
                latestHumanPrompt: prompt, currentOwner: current.owner, mode: current.agentMode,
                contract: instruction.contract, toolInterface: interface, environment: environment,
                ownerRules: prepared.capturedParameters.systemPrompt ?? "", interactionMode: appState.settings.interactionMode,
                projectPolicy: projectPolicy)
            let frozen = TurnDelivery.Instruction(text: composed.text, decision: instruction.decision,
                blocks: composed.blocks.map { .init(title: $0.id, text: $0.text) },
                contract: instruction.contract, directProjectEnvironment: instruction.directProjectEnvironment)
            let result = PointTaskGuidancePreflight(provisional: provisional, predecessor: predecessor,
                rawPrompt: prompt, instruction: frozen, nativeTools: schemas)
            return result.permits(primary) && result.matchesWire(instruction: frozen, schemas: composed.nativeTools)
                ? result : nil
        } catch { return nil }
    }
}
