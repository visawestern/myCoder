import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

@MainActor protocol OrchestratorApprovalDelegation: AnyObject {
    /// - Input: none; the implementation owns its captured attempt.
    /// - Output: true only while that original owner and phase remain current.
    /// - What: late callbacks must not act as a different or retired owner.
    /// - Dependencies: the implementation's captured owner and phase witness.
    func current() -> Bool

    /// - Input: the proposed noncritical tool approval.
    /// - Output: a scoped verdict or nil when no valid delegation is available.
    /// - What: preserve the explicit human approval path when automatic evidence is absent.
    /// - Dependencies: current and the implementation's retained reviewer route.
    func assess(_ approval: PendingToolApproval) async -> Bool?
}

/// A deny-only binding made from the actual original human and direct native
/// turn. Missing proof never delegates a decision and never recaptures the
/// visible chat, its model, or its latest transcript.
@MainActor
final class CapturedOrchestratorToolAuthority: OrchestratorApprovalDelegation {
    private let view: ChatPanelView
    private let turn: TurnPhaseCenter.Turn
    private let predecessor: OrdinaryStoredHistoryScope
    private let bridge: DatabaseBridge
    private let registry: CapturedRoutedProjectRegistryWitness
    private let human: CapturedGuidedParentHumanWitness
    private let prompt: String
    private let persistedMode: String?
    private let routes: OwnedInternalReviewRoutes
    private let store: InternalModelStore
    private let transport: (any DirectChatTransport)?
    private var retired = false

    /// - Input: actual directed host request and its already bound authored proof.
    /// - Output: one scoped authority, or nil to keep the existing manual path.
    /// - What: only an explicit captured Orchestrator build task may delegate routine project actions.
    /// - Dependencies: exact phase, original human, registered project and owned internal routes.
    static func capture(view: ChatPanelView, turn: TurnPhaseCenter.Turn,
        history: DirectOpenAIHistoryAdmission, point: PointTaskGuidanceDispatchInput?,
        predecessor: OrdinaryStoredHistoryScope?, projectRoot: String, mode: AgentMode,
        transport: (any DirectChatTransport)? = nil) -> CapturedOrchestratorToolAuthority? {
        guard case .orchestrator = history, mode == .build,
              let point, let predecessor, point.attemptID == turn.ordinaryWireAttemptID,
              point.preflight.predecessor.owner == predecessor.owner,
              point.preflight.predecessor.storage == predecessor.storage,
              point.preflight.instruction.contract.capturedAdmission != nil,
              point.preflight.provisional.authored.pending.scope.contextMode == .orchestrator,
              point.preflight.provisional.authored.pending.scope.agentMode == mode,
              point.preflight.provisional.plan.receipt.recommendation.recommendedProfile.isExecutionOriented,
              turn.sessionID?.utf8.elementsEqual(predecessor.owner.sessionID.utf8) == true,
              turn.assistantID?.utf8.elementsEqual(point.expected.request.assistantID.utf8) == true,
              projectRoot.hasPrefix("/"), projectRoot != "/",
              predecessor.owner.storedDirectory.utf8.elementsEqual(projectRoot.utf8),
              predecessor.owner.storedProjectID.utf8.elementsEqual(projectRoot.utf8),
              let human = point.preflight.provisional.authored.guidedChildParentHuman(point.preflight.rawPrompt),
              let routes = view.captureOwnedInternalReviewRoutes() else { return nil }
        let bridge = view.appState.databaseBridge
        guard ObjectIdentifier(bridge) == point.preflight.provisional.authored.pending.scope.bridge else { return nil }
        do {
            guard let registry = try bridge.db.captureRoutedProjectRegistry(predecessor) else { return nil }
            let persisted = try bridge.db.getSessionContextMode(sessionId: predecessor.owner.sessionID)
            guard persisted == nil || persisted == ContextMode.orchestrator.rawValue else { return nil }
            let binding = CapturedOrchestratorToolAuthority(view: view, turn: turn, predecessor: predecessor,
                bridge: bridge, registry: registry, human: human, prompt: point.preflight.rawPrompt,
                persistedMode: persisted, routes: routes, transport: transport)
            return binding.current() ? binding : nil
        } catch { return nil }
    }

    private init(view: ChatPanelView, turn: TurnPhaseCenter.Turn, predecessor: OrdinaryStoredHistoryScope,
        bridge: DatabaseBridge, registry: CapturedRoutedProjectRegistryWitness, human: CapturedGuidedParentHumanWitness,
        prompt: String, persistedMode: String?, routes: OwnedInternalReviewRoutes, transport: (any DirectChatTransport)?) {
        self.view = view
        self.turn = turn
        self.predecessor = predecessor
        self.bridge = bridge
        self.registry = registry
        self.human = human
        self.prompt = prompt
        self.persistedMode = persistedMode
        self.routes = routes
        self.store = view.appState.environment.internalModels
        self.transport = transport
    }

    /// - Input: original turn and retained storage/model owner.
    /// - Output: current one-way authorization, never restored after an observed invalidation.
    /// - What: another selected chat supplies neither a different user prompt nor new access.
    /// - Dependencies: original live phase, registered project, exact physical human and current owned routes.
    func current() -> Bool {
        guard !retired, !Task.isCancelled,
              view.appState.databaseBridge === bridge,
              view.appState.environment.internalModels === store,
              view.ownedInternalReviewRoutesCurrent(routes),
              view.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: predecessor.owner.storedDirectory,
                isProjectless: false, predecessor: predecessor, preparedOrdinary: nil, handoff: nil,
                knownNotice: nil, capturedRoutedRegistry: registry) else {
            retired = true
            return false
        }
        do {
            let mode = try bridge.db.getSessionContextMode(sessionId: predecessor.owner.sessionID)
            guard mode == persistedMode, try bridge.db.isCapturedGuidedParentCurrent(registry, human: human)
            else {
                retired = true
                return false
            }
            return true
        } catch {
            retired = true
            return false
        }
    }

    /// - Input: validated noncritical proposal and immutable original human task.
    /// - Output: verdict only if the original route and task still exist after the reply.
    /// - What: never use a global model store/route; validate every physical request attempt.
    /// - Dependencies: owned route transport, InternalModelRunner and exact original user scope.
    func assess(_ approval: PendingToolApproval) async -> Bool? {
        guard current(), !OrchestratorAutoAnswerLogic.isCriticalApproval(approval) else { return nil }
        let service = OrchestratorAutoAnswerService(complete: { system, user in
            try await self.complete(system: system, user: user)
        })
        let verdict = await service.decideApproval(approval, contextSummary: prompt)
        return current() ? verdict : nil
    }

    /// - Input: owned internal request instructions and original user task context.
    /// - Output: current-route response, or cancellation.
    /// - What: completes only through captured owned routes and a current scope.
    /// - Dependencies: InternalModelRunner, completeOwned, current.
    private func complete(system: String, user: String) async throws -> String {
        guard current() else { throw CancellationError() }
        let ownedRoutes = routes
        let result = try await InternalModelRunner.complete(messages: [
            DirectChatMessage(role: "system", content: system), DirectChatMessage(role: "user", content: user)
        ], store: store, rounds: 1, completer: { request in
            try await self.completeOwned(request)
        }, routeResolver: { ownedRoutes.route(for: $0) }, admitDispatch: { @MainActor in self.current() })
        guard current() else { throw CancellationError() }
        return result
    }

    /// - Input: exact internal-model request already resolved by this owner.
    /// - Output: physical owned completion, never a global fallback.
    /// - What: keep transport/settings on the owning actor and authorize at the actual POST.
    /// - Dependencies: OwnedInternalReviewRoutes.
    private func completeOwned(_ request: SpecCompletionRequest) async throws -> String {
        try await routes.complete(request, authorizeDispatch: {
            guard self.current() else { throw CancellationError() }
        }, transport: transport)
    }
}
