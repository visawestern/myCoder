import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Initial saved plain ordinary composer. Standalone requests and exact
/// project discussion/research requests; no key, grant, or provider/client.
@MainActor
package struct OrdinaryTaskGuidanceHostInput {
    let provisional: ComposerTaskGuidanceCapture.Prepared
    let predecessor: OrdinaryStoredHistoryScope
    let prompt: String
    let assistantID: String
    let environment: TaskGuidanceSystemComposition.Environment
    let ownerRules: String
    let interaction: PromptInteractionMode
    let projectPolicy: TaskGuidanceProjectEngineeringPolicy?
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
                  taskID: provisional.authored.pending.scope.owner.taskID, prompt: prompt,
                  inheritedStage: provisional.priorLineage == nil ? nil : provisional.authored.pending.scope.stage),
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
            environment: environment, ownerRules: ownerRules, interactionMode: interaction, projectPolicy: projectPolicy, priorLineage: provisional.priorLineage,
            continuationHuman: provisional.continuationHuman)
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
    private var retired = false

    /// - Input: original guidance, current mounted scope and actual target after normal H05 checks.
    /// - Output: no value or dispatch denial.
    /// - What: recheck the visible owner before first start and exact stored continuation evidence on every POST.
    /// - Dependencies: owner-scoped guidance and captured exact route.
    func authorize(_ input: OrdinaryTaskGuidanceHostInput, panel: ChatPanelView,
                   primary: RotationTarget, target: RotationTarget) throws {
        guard !retired, input.permits(target), physicallyStarted || input.currentScope(panel: panel, primary: primary) != nil
        else {
            retired = true
            throw DirectRouteInvalidated()
        }
        if let prior = input.provisional.priorLineage {
            do {
                let user = input.provisional.authored.pending.human.rowID
                guard let userID = String(data: user, encoding: .utf8),
                      let authored = input.provisional.continuationHuman,
                      try panel.appState.databaseBridge.db.matchesOrdinaryTaskGuidancePredecessor(owner: input.predecessor.owner,
                          expectedStorage: input.predecessor.storage, userID: userID, assistantID: input.assistantID,
                          prompt: input.prompt, expected: prior, authored: authored)
                else { throw DirectRouteInvalidated() }
            } catch {
                retired = true
                throw DirectRouteInvalidated()
            }
        }
    }

    /// - Input: actual ordinary engine request-start for this still-owned turn.
    /// - Output: local first-dispatch evidence, not a permission or provider result.
    /// - What: keep the frozen input usable for this background attempt's later requests.
    /// - Dependencies: original phase and existing H05 presentation.
    func observeRequestStarted(turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                               prepared: PreparedOrdinaryDirectHistory, store: MessageStore) {
        guard !retired, prepared.binding.turn == turn, prepared.taskGuidance != nil else { return }
        do {
            try prepared.admitDispatch(store: store, phases: phases)
            physicallyStarted = true
        } catch { return }
    }
}

extension ChatPanelView {
    /// - Input: actual retained request-start receipt and committed final H05 completion.
    /// - Output: durable exact lineage, or absent evidence; never change the completed answer.
    /// - What: persist only the original authored human metadata before quality review.
    /// - Dependencies: same completed phase, owner-bound SQLite source and original retained dispatch receipt.
    @MainActor @discardableResult
    func persistOrdinaryCompletionLineage(_ candidate: ChatCompletionCandidate) async -> TaskGuidanceLineageRecord? {
        guard case .retained(.ordinary(let receipt))? = candidate.dispatchedGuidance,
              let turn = candidate.turn, !Task.isCancelled else { return nil }
        let bridge = appState.databaseBridge
        let phases = appState.environment.turnPhases
        let scope = receipt.bound.pending.scope
        guard scope.contextMode == .normal, scope.bridge == ObjectIdentifier(bridge),
              phases.turn(for: turn.sessionID) == turn, phases.phase(for: turn.sessionID) == .finished
        else { return nil }
        do {
            let snapshot = try await bridge.prepareOrdinaryStoredHistoryForSend(owner: scope.storedOwner,
                expectedStorage: scope.storage)
            guard !Task.isCancelled, appState.databaseBridge === bridge,
                  let record = try receipt.persistCompletedOrdinaryLineage(bridge: bridge,
                      snapshot: snapshot, turn: turn, phases: phases)
            else { return nil }
            // The typed storage CAS is the only write. Mirror the same value
            // into an existing in-memory original row to prevent a later
            // ordinary metadata save from erasing it. Never recreate a row.
            let session = scope.storedOwner.sessionID
            if let userID = String(data: record.originalUserID, encoding: .utf8),
               let row = snapshot.entries.first(where: { $0.rowID == record.userRowID }),
               let key = messageStore.feeds.keys.first(where: { $0.utf8.elementsEqual(session.utf8) }),
               let feed = messageStore.feeds[key],
               let index = feed.messages.firstIndex(where: {
                   $0.id.utf8.elementsEqual(userID.utf8) && $0.role == .user
                       && $0.content.utf8.elementsEqual(row.record.content.utf8) && !$0.isStreaming
               }),
               feed.messages[index].sendInfo != nil,
               feed.messages[index].sendInfo?.taskGuidanceLineage == nil
                   || feed.messages[index].sendInfo?.taskGuidanceLineage == record {
                messageStore.feeds[key]?.messages[index].sendInfo?.taskGuidanceLineage = record
            }
            return record
        } catch {
            // Failure to retain optional advisory provenance cannot reinterpret a successful answer.
            return nil
        }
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
    ///   Project discussion uses its exact captured root; supported engineering
    ///   retains the existing captured project-policy and tool contract.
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
              !instruction.contract.delegationUnavailable,
              preparation.pack == nil, preparation.warning == nil, !preparation.onlyCurrentRequest,
              preparation.modelText.utf8.elementsEqual(prompt.utf8),
              let provisional = prepared.composerGuidance, let predecessor = prepared.ordinaryPredecessorScope,
              let primary = prepared.capturedRoute.primary,
              (!TaskHarnessCues.isContinuation(prompt) && TaskGuidanceExplicitStageTransition.recognize(prompt) == nil)
                  || provisional.priorLineage != nil,
              (provisional.priorLineage != nil) == (provisional.plan.receipt.recommendation.source == .continuationReceipt
                  || provisional.plan.receipt.explicitStageTransition != nil)
        else { return nil }
        let environment: TaskGuidanceSystemComposition.Environment
        let projectPolicy: TaskGuidanceProjectEngineeringPolicy?
        if prepared.capturedProjectRoot.isEmpty {
            projectPolicy = nil
            guard provisional.authored.pending.scope.owner.projectRoot == nil,
                  instruction.directProjectEnvironment == nil else { return nil }
            environment = .init(workingDirectory: nil, isGitRepository: false,
                                capturedDate: capturedDate, timeZone: timeZone)
        } else {
            let root = prepared.capturedProjectRoot
            projectPolicy = TaskGuidanceProjectEngineeringPolicy.capture(plan: provisional.plan,
                prompt: prompt, existing: instruction, priorLineage: provisional.priorLineage)
            guard ProjectTaskGuidanceAdmission.permits(provisional.plan.receipt.recommendation,
                                                        legacyDecision: instruction.decision, originalPrompt: prompt) || projectPolicy != nil,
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
            prompt: prompt, assistantID: prepared.assistantID, environment: environment,
            ownerRules: prepared.capturedParameters.systemPrompt ?? "",
            interaction: appState.settings.interactionMode, projectPolicy: projectPolicy, finishReport: finishReport)
        return candidate.permits(primary) ? candidate : nil
    }
}
