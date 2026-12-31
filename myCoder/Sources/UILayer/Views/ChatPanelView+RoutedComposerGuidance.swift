import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// The original user gesture, not a retry, role artifact or host-generated goal.
enum RoutedComposerGuidanceSlot {
    @TaskLocal static var current: RoutedComposerGuidanceCapture?
}

@MainActor
final class RoutedComposerGuidanceCapture {
    let prompt: String
    let targetSession: String?
    let predecessor: OrdinaryStoredHistoryScope?
    let presentation: ComposerCommandPresentationOwner?
    let configuration: ModelRoutingConfiguration
    let mode: AgentMode
    let contextMode: ContextMode
    let bridge: DatabaseBridge
    let plainText: Bool
    private var reserved = false

    init(panel: ChatPanelView, predecessor: OrdinaryStoredHistoryScope?, prompt: String,
         sessionID: String?, plainText: Bool) {
        self.prompt = prompt
        self.targetSession = sessionID
        self.predecessor = predecessor
        self.presentation = panel.workspacePanelVisibility?.isPrimaryBacked == true ? panel.commandPresentationOwner() : nil
        self.configuration = panel.appState.modelRoutingConfiguration
        self.mode = panel.appState.agentMode
        self.contextMode = panel.appState.effectiveContextMode
        self.bridge = panel.appState.databaseBridge
        self.plainText = plainText
    }

    /// - Input: actual DirectSend entry and its original authored text.
    /// - Output: one-shot genuine request witness, never reused by retry/reentry.
    /// - What: reserve the capture before any await or automatic continuation.
    /// - Dependencies: exact raw/session bytes and task-local owner.
    func reserve(prompt: String, sessionID: String?) -> Bool {
        guard !reserved else { return false }
        reserved = true
        return self.prompt.utf8.elementsEqual(prompt.utf8)
            && WorkspaceSceneSelectionScope.sameBytes(targetSession, sessionID)
    }

    /// - Input: actual prepared send immediately after the committed human append.
    /// - Output: genuine human language; canonical profile only for an exact saved plain owner.
    /// - What: allow new/attachment requests to retain genuine language without inventing a profile receipt.
    /// - Dependencies: actual mode/route, stored human and live presentation.
    func admit(panel: ChatPanelView, prepared: DirectSendPreparationResult) -> RoutedLanguageAdmission? {
        guard prepared.capturedRoutingMode == .perRole,
              let raw = RoutedRolePromptGuidance(originalHumanPrompt: prompt, plan: nil, ownerRules: prepared.capturedParameters.systemPrompt ?? "") else { return nil }
        let languageOnly = RoutedLanguageAdmission(guidance: raw, observation: nil, capture: self)
        guard plainText, let predecessor, let presentation,
              panel.appState.databaseBridge === bridge, panel.commandPresentationOwner() == presentation,
              panel.appState.modelRoutingConfiguration == configuration, prepared.agentMode == mode,
              prepared.collectionMode == contextMode, let actual = prepared.ordinaryPredecessorScope,
              actual.owner == predecessor.owner, actual.storage == predecessor.storage,
              presentation.storage == predecessor.storage,
              WorkspaceSceneSelectionScope.sameBytes(prepared.sendSessionID, targetSession),
              WorkspaceSceneSelectionScope.sameBytes(presentation.scope.chatID, targetSession),
              let root = ComposerTaskGuidanceCapture.savedRoot(projectID: presentation.scope.projectID,
                  projectPath: presentation.scope.projectPath, owner: predecessor.owner),
              root.value == (prepared.capturedProjectRoot.isEmpty ? nil : Data(prepared.capturedProjectRoot.utf8)),
              let userID = prepared.appendedUserMessageID, let taskID = UUID(uuidString: userID),
              !panel.messageStore.hasUnsavedHistoryChanges else { return languageOnly }
        do {
            let physical = try bridge.db.readTaskGuidanceLatestHuman(owner: predecessor.owner,
                expectedStorage: predecessor.storage, userID: userID, rawAuthoredText: prompt)
            guard try bridge.db.isRoutedGuidanceHumanCurrent(physical, rawPrompt: prompt, allowsCompiledContext: false)
            else { return languageOnly }
            let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: presentation.sceneID,
                sceneVisit: presentation.attachmentID, feedVisit: presentation.feedVisitID,
                databaseVisit: presentation.storage.generation.guidanceVisitIdentity,
                sessionID: Data(predecessor.owner.sessionID.utf8), projectRoot: root.value, taskID: taskID)
            let stage = ComposerTaskGuidanceCapture.initialStage(projectRoot: root.value, prompt: prompt, mode: mode)
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: mode, taskOwner: owner, context: stage)
            guard let guidance = RoutedRolePromptGuidance(originalHumanPrompt: prompt, plan: plan, ownerRules: raw.ownerRules) else { return languageOnly }
            return .init(guidance: guidance, observation: physical, capture: self)
        } catch {
            return languageOnly // A failed advisory read does not invent a saved owner.
        }
    }
}

@MainActor
struct RoutedLanguageAdmission {
    let guidance: RoutedRolePromptGuidance
    let observation: TaskGuidanceStoredHumanObservation?
    let capture: RoutedComposerGuidanceCapture

    /// - Input: same prepared route after initial exact native admission and context compilation.
    /// - Output: current retained physical owner or only the original genuine language witness.
    /// - What: after the initial composer admission do not depend on a later visible chat or model picker.
    ///   Actual physical callbacks separately revalidate the original route and active phase.
    /// - Dependencies: saved original human, storage and exact original database owner.
    func current(panel: ChatPanelView) -> Bool {
        guard observation != nil else { return true }
        return dispatchOwner(state: panel.appState)?.current() == true
    }

    /// - Input: same actual AppState, captured physical human and original storage.
    /// - Output: a denial-only background owner witness after the initial real composer admission.
    /// - What: physical requests depend on retained owner/storage, not which scene is visible later.
    /// - Dependencies: exact same bridge and bounded SQL human/part/route proof.
    func dispatchOwner(state: AppState) -> RoutedGuidanceDispatchOwner? {
        guard let observation else { return nil }
        let bridge = capture.bridge
        let raw = guidance.originalHumanPrompt
        let allowsContext = capture.contextMode != .normal
        return .init(sessionID: observation.owner.sessionID, originalHuman: observation,
                     allowsCompiledContext: allowsContext, current: {
            guard state.databaseBridge === bridge else { return false }
            do {
                return try bridge.db.isRoutedGuidanceHumanCurrent(observation,
                    rawPrompt: raw, allowsCompiledContext: allowsContext)
            } catch { return false }
        })
    }
}

struct RoutedGuidedComposition {
    let instruction: TurnDelivery.Instruction
    let receipt: TaskGuidanceCardPlan.Receipt?
    let roleGuidance: RoutedRolePromptGuidance
}

extension ChatPanelView {
    /// - Input: actual composer gesture before the draft is cleared.
    /// - Output: one routed capture; queue, slash-generated and retry paths stay absent.
    /// - What: no role artifact can establish a human language or profile.
    /// - Dependencies: original routing selection and original raw request.
    @MainActor func captureRoutedComposerGuidance(predecessor: OrdinaryStoredHistoryScope?, prompt: String,
        files: [FileInfo], images: [ClipboardImage], sessionID: String?) -> RoutedComposerGuidanceCapture? {
        guard appState.modelRoutingConfiguration.mode == .perRole,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .init(panel: self, predecessor: predecessor, prompt: prompt, sessionID: sessionID,
                     plainText: files.isEmpty && images.isEmpty)
    }

    /// - Input: actual route's retained instruction and genuine captured human.
    /// - Output: same contract with canonical English applicable profile, or language-only invariant.
    /// - What: never introduce a tool, profile ownership or unrequested engineering work.
    /// - Dependencies: canonical system composition, saved environment and existing tool contract.
    @MainActor func makeRoutedGuidedInstruction(_ admission: RoutedLanguageAdmission?,
        prepared: DirectSendPreparationResult, existing: TurnDelivery.Instruction) -> RoutedGuidedComposition? {
        guard let admission else { return nil }
        if let plan = admission.guidance.plan,
           let composed = composeRoutedSystem(plan: plan, admission: admission, prepared: prepared, existing: existing) {
            return .init(instruction: composed, receipt: plan.receipt, roleGuidance: admission.guidance)
        }
        // An all-reader graph applies its own verified role-specific plan, not
        // a nominal writer's unavailable environment. If a real writer is
        // present, however, a failed canonical writer composition cannot
        // continue with different profile claims in its reader nodes.
        let hasWriter = prepared.agentMode != .plan && prepared.capturedRoutedRoleRoutes?.hasExecutionWriter == true
        let roleGuidance: RoutedRolePromptGuidance
        if hasWriter {
            guard let languageOnly = RoutedRolePromptGuidance(originalHumanPrompt: admission.guidance.originalHumanPrompt,
                plan: nil, ownerRules: admission.guidance.ownerRules) else { return nil }
            roleGuidance = languageOnly
        } else { roleGuidance = admission.guidance }
        let rule = TaskGuidanceCardPlan.invariantBlock.text + "\nApply implementation, TDD and engineering workflow only if they are relevant to the original genuine human request. Do not force them on conversation or research."
        let block = HarnessPromptQuality.NamedBlock(title: "Original human language", text: rule)
        return .init(instruction: .init(text: existing.text + "\n\n" + rule, decision: existing.decision,
            blocks: existing.blocks + [block], contract: existing.contract,
            directProjectEnvironment: existing.directProjectEnvironment), receipt: nil, roleGuidance: roleGuidance)
    }

    /// - Input: saved profile and exact existing writer contract.
    /// - Output: canonical scoped system text, or nil when the nominal transport cannot prove this environment.
    /// - What: retain a matching existing engineering policy only for actual requested project work.
    /// - Dependencies: TaskGuidanceSystemComposition and current direct environment.
    @MainActor private func composeRoutedSystem(plan: TaskGuidanceCardPlan.Plan, admission: RoutedLanguageAdmission,
        prepared: DirectSendPreparationResult, existing: TurnDelivery.Instruction) -> TurnDelivery.Instruction? {
        let root = plan.receipt.taskOwner.projectRoot
        let environment = existing.directProjectEnvironment
        guard root == environment.map({ Data($0.workingDirectory.utf8) }) else { return nil }
        let policy = TaskGuidanceProjectEngineeringPolicy.capture(plan: plan, prompt: admission.guidance.originalHumanPrompt, existing: existing)
        do {
            let composed = try TaskGuidanceSystemComposition.compose(guidance: plan,
                latestHumanPrompt: admission.guidance.originalHumanPrompt, currentOwner: plan.receipt.taskOwner,
                mode: prepared.agentMode, contract: existing.contract,
                toolInterface: existing.contract.names.isEmpty ? .textOnly : .nativeWithEmulatedFallback,
                environment: .init(workingDirectory: environment?.workingDirectory,
                    isGitRepository: environment?.isGitRepository ?? false, capturedDate: Date(), timeZone: .current),
                ownerRules: prepared.capturedParameters.systemPrompt ?? "",
                interactionMode: appState.settings.interactionMode, projectPolicy: policy)
            return .init(text: composed.text, decision: existing.decision,
                blocks: composed.blocks.map { .init(title: $0.id, text: $0.text) },
                contract: existing.contract, directProjectEnvironment: environment)
        } catch { return nil }
    }
}
