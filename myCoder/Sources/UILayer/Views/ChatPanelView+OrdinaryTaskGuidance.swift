import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Project-specific host policy must not disappear merely because the new
/// recommendation uses a narrower lexical vocabulary than the existing harness.
package enum ProjectTaskGuidanceAdmission {
    /// - Input: current typed recommendation and actual legacy project decision.
    /// - Output: whether the bounded discussion profile may replace legacy instructions.
    /// - What: keep specifically classified engineering policy when the new profile falls back neutrally.
    /// - Dependencies: TaskGuidanceProfileSelection and HarnessDecision.
    static func permits(_ recommendation: TaskGuidanceProfileSelection.Recommendation,
                        legacyDecision: HarnessDecision) -> Bool {
        let discussion: [TaskGuidanceProfile] = [.conversation, .brainstorm, .research, .deepResearch]
        guard discussion.contains(recommendation.recommendedProfile) else { return false }
        // The general fallback can advertise write tools and change modules even
        // for ordinary conversation. Only a specific existing engineering
        // decision is enough to preserve its policy against a neutral fallback.
        return recommendation.source != .neutralFallback || legacyDecision.isGeneral || !legacyDecision.changesCode
    }
}

/// Initial saved plain ordinary composer. Standalone requests and exact
/// project discussion/research requests; no key, grant, or provider/client.
@MainActor
package struct OrdinaryTaskGuidanceHostInput {
    let provisional: ComposerTaskGuidanceCapture.Prepared
    let predecessor: OrdinaryStoredHistoryScope
    let prompt: String
    let environment: TaskGuidanceSystemComposition.Environment
    let ownerRules: String
    let interaction: PromptInteractionMode
    let finishReport: @MainActor (TurnDelivery.Instruction, TaskGuidanceCardPlan.Receipt?) -> ContextAssemblyReport?

    /// - Input: actual content-free primary/physical route.
    /// - Output: true only for the captured provider/model/endpoint bytes.
    /// - What: do not move bound task advice across provider rotation.
    /// - Dependencies: actual captured ordinary authored proof.
    func permits(_ target: RotationTarget) -> Bool {
        TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(
            baseURL: target.baseURL, apiKey: nil, model: target.model),
            providerID: target.providerID, modelID: target.model) == provisional.authored.pending.scope.route
    }

    /// - Input: actual mounted owner and content-free primary after asynchronous projection.
    /// - Output: the same retained exact provisional scope, or nil.
    /// - What: deny A→B→A and changed route/mode before final installation.
    /// - Dependencies: actual scene/bridge/storage observation.
    func currentScope(panel: ChatPanelView, primary: RotationTarget) -> TaskGuidanceOwnerReceipt.Scope? {
        guard permits(primary), panel.appState.modelRoutingConfiguration.rotation.isEmpty,
              let current = panel.composerTaskGuidanceScope(predecessor: predecessor,
                  taskID: provisional.authored.pending.scope.owner.taskID),
              current == provisional.authored.pending.scope else { return nil }
        return current
    }

    /// - Input: live mounted panel, same H05 snapshot, admitted phase and already selected schemas.
    /// - Output: one final instruction or a local refusal before binding/POST.
    /// - What: reobserve exact scene/database/route; use existing tool contract,
    ///   with native or host text interface as actually supplied.
    /// - Dependencies: composerTaskGuidanceScope and final composition.
    func resolve(panel: ChatPanelView, primary: RotationTarget, snapshot: OrdinaryStoredHistorySnapshot,
                 turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter, instruction: TurnDelivery.Instruction,
                 nativeTools: [ToolSchema]?) throws -> TaskGuidanceFinalComposition.Prepared {
        guard let current = currentScope(panel: panel, primary: primary)
        else { throw OrdinaryDirectHistoryFailure.staleTurn }
        let interface: TaskGuidanceSystemComposition.ToolInterface = nativeTools != nil
            ? .native : (instruction.contract.names.isEmpty ? .textOnly : .emulated)
        let resolved = TaskGuidanceFinalComposition.bindAndCompose(authored: provisional.authored,
            plan: provisional.plan, latestHumanPrompt: prompt, scope: current, actualRoute: current.route,
            bridge: panel.appState.databaseBridge, snapshot: snapshot, turn: turn, phases: phases,
            existing: instruction, actualNativeTools: nativeTools, toolInterface: interface,
            environment: environment, ownerRules: ownerRules, interactionMode: interaction)
        guard let result = resolved.prepared else { throw OrdinaryDirectHistoryFailure.staleTurn }
        return result
    }
}

/// Denial-only, in-memory fence for the first actual ordinary provider dispatch.
/// Preliminary quota/archive authorization must not permit a stale mounted
/// scene. After the actual request-start event the frozen route may continue
/// behind another visible chat, under its original existing H05 owner gate.
@MainActor
final class OrdinaryTaskGuidanceDispatchFence {
    private var physicallyStarted = false

    /// - Input: original guidance, current mounted scope and actual target after normal H05 checks.
    /// - Output: no value or dispatch denial.
    /// - What: recheck every preliminary permission until actual provider request-start.
    /// - Dependencies: owner-scoped guidance and captured exact route.
    func authorize(_ input: OrdinaryTaskGuidanceHostInput, panel: ChatPanelView,
                   primary: RotationTarget, target: RotationTarget) throws {
        guard input.permits(target), physicallyStarted || input.currentScope(panel: panel, primary: primary) != nil
        else { throw DirectRouteInvalidated() }
    }

    /// - Input: actual ordinary engine request-start for this still-owned turn.
    /// - Output: local first-dispatch evidence, not a permission or provider result.
    /// - What: keep the frozen input usable for this background attempt's later requests.
    /// - Dependencies: original phase and existing H05 presentation.
    func observeRequestStarted(turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                               prepared: PreparedOrdinaryDirectHistory, store: MessageStore) {
        guard prepared.binding.turn == turn, prepared.taskGuidance != nil else { return }
        do {
            try prepared.admitDispatch(store: store, phases: phases)
            physicallyStarted = true
        } catch { return }
    }
}

extension ChatPanelView {
    /// - Input: the exact composed instruction and its resolved guidance receipt.
    /// - Output: factual profile/contract/ordered block size summary.
    /// - What: do not present the legacy tool-selection decision as the sent guidance profile.
    /// - Dependencies: immutable final task guidance plan receipt.
    @MainActor func finalTaskGuidanceJournalSummary(_ actual: TurnDelivery.Instruction,
                                                     receipt: TaskGuidanceCardPlan.Receipt?) -> String {
        guard let receipt else { return TurnDelivery.journalSummary(actual) }
        let profile = receipt.recommendation.recommendedProfile.rawValue
        var lines = ["System instruction: \(actual.text.utf8.count) B · Task guidance profile: \(profile)",
                     actual.contractLine]
        for block in actual.blocks {
            lines.append("· \(block.title): \(block.bytes) B")
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: original composer preparation, actual plain context and unchanged legacy contract.
    /// - Output: optional initially eligible guidance host; unsupported routes keep their existing path.
    /// - What: no goal, retry, queued request, attachments, notice or rotation.
    ///   Project discussion may use its exact captured root; engineering profiles
    ///   retain the existing project-specific policy until separately verified.
    /// - Dependencies: G-A1 saved authored proof and normal send preparation.
    @MainActor func makeOrdinaryTaskGuidanceHost(
        prepared: DirectSendPreparationResult, prompt: String, preparation: SendContextPreparation,
        instruction: TurnDelivery.Instruction, initialPlainComposer: Bool,
        capturedDate: Date, timeZone: TimeZone,
        finishReport: @escaping @MainActor (TurnDelivery.Instruction, TaskGuidanceCardPlan.Receipt?) -> ContextAssemblyReport?
    ) -> OrdinaryTaskGuidanceHostInput? {
        guard initialPlainComposer, prepared.collectionMode == .normal,
              prepared.capturedRoutingMode == .single,
              prepared.priorAttachedFiles.isEmpty, prepared.projectContinuationHandoff == nil,
              prepared.sendSessionID != nil, appState.sessionGoal(forSession: prepared.sendSessionID) == nil,
              appState.modelRoutingConfiguration.rotation.isEmpty,
              !TaskHarnessCues.isContinuation(prompt), !instruction.contract.delegationUnavailable,
              preparation.pack == nil, preparation.warning == nil, !preparation.onlyCurrentRequest,
              preparation.modelText.utf8.elementsEqual(prompt.utf8),
              let provisional = prepared.composerGuidance, let predecessor = prepared.ordinaryPredecessorScope,
              let primary = prepared.capturedRoute.primary
        else { return nil }
        let environment: TaskGuidanceSystemComposition.Environment
        if prepared.capturedProjectRoot.isEmpty {
            guard provisional.authored.pending.scope.owner.projectRoot == nil,
                  instruction.directProjectEnvironment == nil else { return nil }
            environment = .init(workingDirectory: nil, isGitRepository: false,
                                capturedDate: capturedDate, timeZone: timeZone)
        } else {
            let root = prepared.capturedProjectRoot
            guard ProjectTaskGuidanceAdmission.permits(provisional.plan.receipt.recommendation,
                                                        legacyDecision: instruction.decision),
                  let observed = instruction.directProjectEnvironment,
                  observed.workingDirectory.utf8.elementsEqual(root.utf8),
                  prepared.capturedToolRoot.utf8.elementsEqual(root.utf8),
                  predecessor.owner.storedDirectory.utf8.elementsEqual(root.utf8),
                  provisional.authored.pending.scope.owner.projectRoot == Data(root.utf8) else { return nil }
            // Reuse the very same Git result already observed by TurnDelivery; do not rescan the project.
            environment = .init(workingDirectory: root, isGitRepository: observed.isGitRepository,
                                capturedDate: capturedDate, timeZone: timeZone)
        }
        let candidate = OrdinaryTaskGuidanceHostInput(provisional: provisional, predecessor: predecessor,
            prompt: prompt, environment: environment,
            ownerRules: prepared.capturedParameters.systemPrompt ?? "",
            interaction: appState.settings.interactionMode, finishReport: finishReport)
        return candidate.permits(primary) ? candidate : nil
    }
}
