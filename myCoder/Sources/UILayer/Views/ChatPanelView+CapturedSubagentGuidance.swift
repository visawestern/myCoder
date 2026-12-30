import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension ChatPanelView {
    /// - Input: original direct parent turn, the actual admitted guidance (if present), its registry and advertised contract.
    /// - Output: the existing legacy launcher or a same-owner, same-route captured read-only child launcher.
    /// - What: only actual guided parent tool turns can propagate canonical task advice; no selected-workspace substitution.
    /// - Dependencies: prepared ordinary/point guidance, exact live tool-owner and SubagentRunner.
    @MainActor func taskToolSubagentLauncher(primary: RotationTarget, turn: TurnPhaseCenter.Turn,
        projectRoot: String, instruction: TurnDelivery.Instruction, preparedOrdinary: PreparedOrdinaryDirectHistory?,
        ordinaryGuidance: OrdinaryTaskGuidanceHostInput?, pointGuidance: PointTaskGuidanceDispatchInput?,
        predecessor: OrdinaryStoredHistoryScope?) -> (String, String) async -> String {
        let fallback = SubagentRunner.Transport.openAICompatible(
            baseURL: URL(string: primary.baseURL) ?? URL(fileURLWithPath: "/"),
            apiKey: primary.apiKey ?? "", model: primary.model)
        guard ordinaryGuidance != nil || pointGuidance != nil else {
            return subagentLauncher(projectRoot: projectRoot, transport: routedSubagentTransport(fallback: fallback),
                sessionID: turn.sessionID, assistantID: turn.assistantID, allowedTools: Set(instruction.contract.names))
        }
        guard let parent = capturedSubagentParent(turn: turn, instruction: instruction, preparedOrdinary: preparedOrdinary,
            ordinaryGuidance: ordinaryGuidance, pointGuidance: pointGuidance), let predecessor,
              let url = URL(string: primary.baseURL), url.absoluteString.utf8.elementsEqual(primary.baseURL.utf8),
              predecessor.owner.storedDirectory.utf8.elementsEqual(projectRoot.utf8),
              parent.provisional.authored.pending.scope.storedOwner == predecessor.owner,
              parent.provisional.authored.pending.scope.storage == predecessor.storage,
              let registry = try? appState.databaseBridge.db.captureRoutedProjectRegistry(predecessor) // best-effort: no exact registered parent means no guided child
        else { return { _, _ in CapturedSubagentGuidance.unavailable } }
        let current: @MainActor @Sendable () -> Bool = {
            do {
                try DirectRequestDispatch.validate(primary, custom: self.appState.customProviders,
                    local: LocalProviderLogic.load(defaults: self.appState.defaults))
            } catch { return false }
            let assignment = ModelAssignment(providerID: primary.providerID, modelID: primary.model)
            let kind = RoleTransportResolver.kind(for: assignment, context: self.appState.roleTransportContext())
            guard case .openAICompatible(let endpoint, let key, let model) = kind,
                  CapturedRoutedWriterRoutes.same(primary, .init(providerID: primary.providerID,
                    baseURL: endpoint, apiKey: key, model: model)) else { return false }
            return self.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: projectRoot, isProjectless: false,
                predecessor: predecessor, preparedOrdinary: preparedOrdinary, handoff: nil, knownNotice: nil,
                capturedRoutedRegistry: registry)
        }
        guard let capture = CapturedSubagentGuidance(authored: parent.provisional.authored,
            plan: parent.provisional.plan, originalHumanPrompt: parent.rawPrompt, contract: instruction.contract,
            registry: registry, bridge: appState.databaseBridge, primary: primary, current: current)
        else { return { _, _ in CapturedSubagentGuidance.unavailable } }
        var context = SubagentRunner.Context(parentSessionID: registry.owner.sessionID, projectKey: registry.owner.storedProjectID,
            directory: registry.owner.storedDirectory, projectRoot: projectRoot,
            transport: .openAICompatible(baseURL: url, apiKey: primary.apiKey ?? "", model: primary.model),
            allowedTools: capture.allowedTools, quotaGate: appState.environment.quotaGate,
            console: appState.environment.console, toolServices: appState.environment.toolServices)
        context.capturedGuidance = capture
        let roleContext = appState.roleTransportContext()
        context.requestDomain = roleContext.requestDomain
        context.requestQuotaProviders = roleContext.customProviders
        let captured = context
        return { description, prompt in
            await SubagentRunner.launch(description: description, prompt: prompt, context: captured)
        }
    }

    /// - Input: actual admitted parent request and its immutable final instruction.
    /// - Output: already observed human guidance, not any child-assigned text or new classifier.
    /// - What: prove the ordinary final owner/receipt or exact point compiled owner before delegating.
    /// - Dependencies: H05 final guidance binding and existing point dispatch identity.
    @MainActor private func capturedSubagentParent(turn: TurnPhaseCenter.Turn, instruction: TurnDelivery.Instruction,
        preparedOrdinary: PreparedOrdinaryDirectHistory?, ordinaryGuidance: OrdinaryTaskGuidanceHostInput?,
        pointGuidance: PointTaskGuidanceDispatchInput?)
        -> (provisional: ComposerTaskGuidanceCapture.Prepared, rawPrompt: String)? {
        if let ordinaryGuidance, let preparedOrdinary, let final = preparedOrdinary.taskGuidance {
            guard pointGuidance == nil, preparedOrdinary.binding.turn == turn, final.bound.attemptID == turn.ordinaryWireAttemptID,
                  final.bound.identifies(ordinaryGuidance.provisional.plan), final.guidance == ordinaryGuidance.provisional.plan.receipt,
                  final.instruction.contract.matchesCapturedExecutionSnapshot(instruction.contract) else { return nil }
            return (ordinaryGuidance.provisional, ordinaryGuidance.prompt)
        }
        guard ordinaryGuidance == nil, preparedOrdinary == nil, let pointGuidance,
              pointGuidance.attemptID == turn.ordinaryWireAttemptID,
              pointGuidance.preflight.instruction.text.utf8.elementsEqual(instruction.text.utf8),
              pointGuidance.preflight.instruction.contract.matchesCapturedExecutionSnapshot(instruction.contract)
        else { return nil }
        return (pointGuidance.preflight.provisional, pointGuidance.preflight.rawPrompt)
    }
}
