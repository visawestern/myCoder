import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Immediate original-human Serve intake. Neither a host-generated request
/// nor a later selected route can create one. An absent receipt only leaves
/// the existing explicit user-approval path.
@MainActor
package final class LegacyServeOrchestratorIntake {
    let userID: String
    let logicalMessageID: String
    let source: LegacyServeRetrySource
    private let scope: OrdinaryStoredHistoryScope
    private let birth: OrchestratorHumanIntake.OwnerState
    private let policy: OrchestratorHumanIntake
    private let bridge: DatabaseBridge
    private let store: InternalModelStore
    private let ownedRoutes: OwnedInternalReviewRoutes
    private let providerRevision: Int
    private let routingRevision: Int
    private let reservation: UUID
    private var bound: OrchestratorHumanIntake.BoundHuman?
    private var attempt: OrchestratorHumanIntake.Attempt?

    private init(userID: String, logicalMessageID: String, source: LegacyServeRetrySource,
        scope: OrdinaryStoredHistoryScope, birth: OrchestratorHumanIntake.OwnerState,
        policy: OrchestratorHumanIntake, state: AppState, ownedRoutes: OwnedInternalReviewRoutes,
        reservation: UUID) {
        self.userID = userID
        self.logicalMessageID = logicalMessageID
        self.source = source
        self.scope = scope
        self.birth = birth
        self.policy = policy
        bridge = state.databaseBridge
        store = state.environment.internalModels
        self.ownedRoutes = ownedRoutes
        providerRevision = state.providerCatalogRevision
        routingRevision = state.modelRoutingRevision
        self.reservation = reservation
    }

    /// - Input: actual accepted original composer/API origin before draft clear or detachment.
    /// - Output: one inert Serve intake on the exact registered saved owner, otherwise nil.
    /// - What: no queued, role-only, generated or ordinary/Point request can acquire it.
    /// - Dependencies: original mounted scope, one-use policy, actual owned internal routes.
    static func capture(view: ChatPanelView, origin: ComposerSendProvenance, wasLoading: Bool,
        plainRequest: Bool, predecessor: OrdinaryStoredHistoryScope?, sessionID: String?,
        reservation: UUID?, prompt: String, files: [FileInfo], images: [ClipboardImage])
        -> LegacyServeOrchestratorIntake? {
        let state = view.appState
        guard origin.isHumanAuthored, !wasLoading, plainRequest, files.isEmpty, images.isEmpty,
              let predecessor, let reservation, sessionID?.utf8.elementsEqual(predecessor.owner.sessionID.utf8) == true,
              state.effectiveContextMode == .orchestrator, state.agentMode == .build,
              state.modelRoutingConfiguration.mode == .single,
              SendRouteResolver.route(selectedProviderID: state.selectedProviderID, selectedModel: state.effectiveSelectedModel(),
                serverConnected: state.serverConnected, isACP: state.isSelectedACPProvider,
                customProviders: state.customProviders, localProviders: LocalProviderLogic.load(defaults: state.defaults),
                serverProviderIDs: state.serverProviders.map(\.id), credentialLookup: { _ in nil }) == .mimoServe
        else { return nil }
        let taskID = UUID()
        let provider = state.selectedProviderID
        let model = state.effectiveSelectedModel()
        guard let identity = TaskGuidanceOwnerReceipt.RouteIdentity(route: .mimoServe, providerID: provider, modelID: model),
              let scope = view.composerTaskGuidanceScope(predecessor: predecessor, taskID: taskID,
                prompt: prompt, serveRouteIdentity: identity),
              let registry = try? state.databaseBridge.db.captureRoutedProjectRegistry(predecessor), // best-effort: an unavailable registered owner prevents delegated authority
              let routes = view.captureOwnedInternalReviewRoutes(),
              (try? state.databaseBridge.db.getSessionContextMode(sessionId: predecessor.owner.sessionID)) // best-effort: a failed mode read is not evidence of Orchestrator
                == ContextMode.orchestrator.rawValue else { return nil }
        let originalMessageID = MessageIDGenerator.next()
        let options = SessionSendLogic.buildSendOptions(agentMode: .build,
            selectedVariant: state.selectedVariant.isEmpty ? nil : state.selectedVariant, modelID: model,
            selectedProviderID: provider, providers: state.serverProviders, customProviders: state.customProviders,
            messageID: originalMessageID, accessLevel: .askBeforeChanges, localProviderIDs: state.localProviderIDs)
        let source = LegacyServeRetrySource(client: state.mimoClient, bridge: ObjectIdentifier(state.databaseBridge),
            connectionEpoch: state.server.routedRoleConnectionEpoch, provider: provider, model: model, contextMode: .orchestrator, agentMode: .build,
            routing: state.modelRoutingConfiguration, options: options,
            parameters: ModelParameterResolver.parameters(for: model, defaults: state.defaults),
            selectionEpoch: state.sessionRecords.selectionEpoch, workspaceVisit: state.tabs.workspaceSelectionGeneration,
            browserPanelAtAdmission: state.webBrowserCast.config)
        let birth = OrchestratorHumanIntake.OwnerState(scope: scope, registry: registry,
            modeEpoch: state.databaseBridge.db.contextModeAuthorityEpoch(sessionID: predecessor.owner.sessionID),
            routesEpoch: state.environment.internalModels.authorityRevision)
        guard source.matches(view, agentModeOverride: nil),
              let policy = OrchestratorHumanIntake(owner: birth, origin: .human,
                userID: taskID.uuidString, rawPrompt: prompt, logicalMessageID: originalMessageID,
                destination: .immediate(reservation: reservation))
        else { return nil }
        return .init(userID: taskID.uuidString, logicalMessageID: originalMessageID, source: source,
            scope: predecessor, birth: birth, policy: policy, state: state, ownedRoutes: routes, reservation: reservation)
    }

    /// - Input: the original actual preparation's immutable selected route, mode, root and predecessor.
    /// - Output: one claim, not execution permission.
    /// - What: no check can silently substitute a fresh UI route or different user ID.
    /// - Dependencies: preassigned original owner scope, reserved intake and actual captured route.
    func claimForAppend(view: ChatPanelView, predecessor: OrdinaryStoredHistoryScope?,
        route: CapturedDirectRoute, modelID: String, contextMode: ContextMode, agentMode: AgentMode,
        projectRoot: String, sessionID: String?, messageID: String, prompt: String) -> OrchestratorHumanIntake.Claim? {
        guard let predecessor, predecessor.owner == scope.owner, predecessor.storage == scope.storage,
              route.route == .mimoServe, route.providerID.utf8.elementsEqual(source.provider.utf8),
              modelID.utf8.elementsEqual(source.model.utf8), contextMode == .orchestrator, agentMode == .build,
              projectRoot.utf8.elementsEqual(scope.owner.storedDirectory.utf8),
              sessionID?.utf8.elementsEqual(scope.owner.sessionID.utf8) == true,
              logicalMessageID.utf8.elementsEqual(messageID.utf8),
              let liveScope = view.composerTaskGuidanceScope(predecessor: predecessor,
                taskID: birth.scope.owner.taskID, prompt: prompt, serveRouteIdentity: birth.scope.route),
              liveScope == birth.scope, let live = owner(view)
        else {
            policy.retire()
            return nil
        }
        return policy.claim(.immediate(reservation: reservation), owner: live, userID: userID, rawPrompt: prompt)
    }

    /// - Input: the exact actual immediate append ID, before a compiler or assistant shell.
    /// - Output: only one author proof on the same physically persisted original human.
    /// - What: failed/unsaved/newer or changed-owner history stays manual.
    /// - Dependencies: bounded latest-user Storage receipt, existing policy.
    func observeAppend(view: ChatPanelView, claim: OrchestratorHumanIntake.Claim, appendedID: String?, text: String) {
        guard appendedID?.utf8.elementsEqual(userID.utf8) == true,
              !view.messageStore.hasUnsavedHistoryChanges, let live = owner(view),
              let observation = try? bridge.db.readTaskGuidanceLatestHuman(owner: scope.owner, // best-effort: unavailable original-human evidence leaves the path manual
                expectedStorage: scope.storage, userID: userID, rawAuthoredText: text)
        else {
            policy.retire()
            return
        }
        bound = policy.complete(claim, outcome: .immediateCommitted, owner: live,
            observation: observation, humanCurrent: humanCurrent)
    }

    /// - Input: actual first local attempt and persisted original human.
    /// - Output: active first receipt or manual-only fallback.
    /// - What: bind before the first Serve HTTP request, not from a later model response.
    /// - Dependencies: actual TurnPhaseCenter and fresh captured owner.
    func bindFirst(view: ChatPanelView, turn: TurnPhaseCenter.Turn) {
        guard let bound, let live = owner(view) else {
            policy.retire()
            return
        }
        attempt = policy.bindFirstAttempt(bound, owner: live, turn: turn, phases: view.appState.environment.turnPhases,
            humanCurrent: humanCurrent)
    }

    /// - Input: already admitted original busy owner and existing synchronous host continuation.
    /// - Output: actual host turn; only a distinct valid continuing attempt retains automatic evidence.
    /// - What: no second append/mint on retry, no alternate identity or logical message.
    /// - Dependencies: LegacyServeRetryOwner.admits, active old/new phase and one-use policy.
    func continueBusy(view: ChatPanelView, previous: TurnPhaseCenter.Turn, logicalID: String,
        begin: () -> TurnPhaseCenter.Turn) -> TurnPhaseCenter.Turn {
        var created: TurnPhaseCenter.Turn?
        if let attempt, attempt.turn == previous {
            self.attempt = policy.rebindServeBusy(attempt, logicalMessageID: logicalID,
                phases: view.appState.environment.turnPhases, revalidateOwner: { self.owner(view) },
                humanCurrent: humanCurrent, continueExistingTurn: { _ in
                    let turn = begin()
                    created = turn
                    return turn
                })
        } else { policy.retire() }
        // Failed evidence may not prevent an otherwise admitted legacy retry;
        // it just cannot delegate. The host continuation is never called twice.
        return created ?? begin()
    }

    /// - Input: exact actual Serve tool loop attempt.
    /// - Output: a per-attempt presenter authority, never the mutable next attempt.
    /// - What: late approval callbacks cannot migrate to a successful retry.
    /// - Dependencies: existing captured human and owner store.
    func approval(view: ChatPanelView, turn: TurnPhaseCenter.Turn,
                  transport: (any DirectChatTransport)? = nil) -> LegacyServeOrchestratorApproval? {
        guard let attempt, attempt.turn == turn, current(view: view, attempt: attempt) else { return nil }
        return .init(intake: self, view: view, attempt: attempt, transport: transport)
    }

    /// - Input: the original phase-bound attempt and its owning mounted view.
    /// - Output: true only for the same current retained owner and original human.
    /// - What: reject a different attempt without letting it retire a valid successor; retire a lost owner.
    /// - Dependencies: owner, policy.isCurrent, humanCurrent.
    fileprivate func current(view: ChatPanelView, attempt: OrchestratorHumanIntake.Attempt) -> Bool {
        guard self.attempt == attempt else { return false }
        guard let live = owner(view) else {
            policy.retire()
            return false
        }
        return policy.isCurrent(attempt, owner: live, phases: view.appState.environment.turnPhases, humanCurrent: humanCurrent)
    }

    /// - Input: the mounted owner of the captured Serve request.
    /// - Output: fresh same-owner evidence, or nil if any identity or authority check no longer holds.
    /// - What: validate the retained database, registry, original route, revisions and context mode.
    /// - Dependencies: original source, exact predecessor, owned internal routes and Storage.
    private func owner(_ view: ChatPanelView) -> OrchestratorHumanIntake.OwnerState? {
        let state = view.appState
        guard !Task.isCancelled, view.appState.databaseBridge === bridge,
              state.environment.internalModels === store, state.providerCatalogRevision == providerRevision,
              state.modelRoutingRevision == routingRevision, view.ownedInternalReviewRoutesCurrent(ownedRoutes),
              source.matches(view, agentModeOverride: nil),
              view.isSettledOrdinaryPredecessorCurrent(scope, sessionID: scope.owner.sessionID),
              (try? bridge.db.getSessionContextMode(sessionId: scope.owner.sessionID)) == ContextMode.orchestrator.rawValue, // best-effort: unavailable current mode retires the grant
              (try? bridge.db.isRoutedProjectRegistryCurrent(birth.registry)) == true // best-effort: unavailable registry cannot prove the captured owner
        else { return nil }
        return .init(scope: birth.scope, registry: birth.registry,
            modeEpoch: bridge.db.contextModeAuthorityEpoch(sessionID: scope.owner.sessionID),
            routesEpoch: store.authorityRevision)
    }

    /// - Input: none; this intake already owns its current attempt.
    /// - Output: none; the attempt and underlying receipt are retired.
    /// - What: discard automatic authority rather than reuse it after an invalidated continuation.
    /// - Dependencies: OrchestratorHumanIntake.retire.
    func revoke() {
        attempt = nil
        policy.retire()
    }

    /// - Input: exact saved original-human witness.
    /// - Output: true only while the original row and project registry remain current.
    /// - What: a failed storage read cannot authorize the delegated tool.
    /// - Dependencies: DatabaseManager.isCapturedGuidedParentCurrent.
    private func humanCurrent(_ witness: CapturedGuidedParentHumanWitness) -> Bool {
        (try? bridge.db.isCapturedGuidedParentCurrent(birth.registry, human: witness)) == true // best-effort: failed original-human recheck denies automatic authority
    }

    fileprivate var originalPrompt: String? { bound?.prompt }
    fileprivate var internalStore: InternalModelStore { store }
    fileprivate var internalRoutes: OwnedInternalReviewRoutes { ownedRoutes }
}

/// The tool presenter gets only its immutable per-attempt handle.
@MainActor
final class LegacyServeOrchestratorApproval: OrchestratorApprovalDelegation {
    private let intake: LegacyServeOrchestratorIntake
    private let view: ChatPanelView
    private let attempt: OrchestratorHumanIntake.Attempt
    private let transport: (any DirectChatTransport)?

    init(intake: LegacyServeOrchestratorIntake, view: ChatPanelView, attempt: OrchestratorHumanIntake.Attempt,
         transport: (any DirectChatTransport)?) {
        self.intake = intake
        self.view = view
        self.attempt = attempt
        self.transport = transport
    }

    /// - Input: none; uses this immutable attempt handle.
    /// - Output: true only while this specific bound attempt is current.
    /// - What: never migrate a late approval to a newer retry.
    /// - Dependencies: retained intake.current and exact attempt.
    func current() -> Bool { intake.current(view: view, attempt: attempt) }

    /// - Input: noncritical validated proposal from this same local Serve runtime.
    /// - Output: exact owned model verdict or nil, never a global resolver.
    /// - What: check before and after physical completion and on cancellation.
    /// - Dependencies: original human and retained internal routes.
    func assess(_ approval: PendingToolApproval) async -> Bool? {
        guard current(), !OrchestratorAutoAnswerLogic.isCriticalApproval(approval),
              let prompt = intake.originalPrompt else { return nil }
        let service = OrchestratorAutoAnswerService(complete: { system, user in
            try await self.complete(system: system, user: user)
        })
        let verdict = await service.decideApproval(approval, contextSummary: prompt)
        return current() ? verdict : nil
    }

    /// - Input: owned reviewer system and user messages for the original task.
    /// - Output: current-route completion, or cancellation.
    /// - What: route the review only through the retained internal model owner and recheck after return.
    /// - Dependencies: InternalModelRunner, completeOwned and current.
    private func complete(system: String, user: String) async throws -> String {
        guard current() else { throw CancellationError() }
        let routes = intake.internalRoutes
        let result = try await InternalModelRunner.complete(messages: [
            DirectChatMessage(role: "system", content: system), DirectChatMessage(role: "user", content: user)
        ], store: intake.internalStore, rounds: 1, completer: { request in
            try await self.completeOwned(request)
        }, routeResolver: { routes.route(for: $0) }, admitDispatch: { @MainActor in self.current() })
        guard current() else { throw CancellationError() }
        return result
    }

    /// - Input: already resolved request from this captured internal reviewer.
    /// - Output: physical owned completion, or local cancellation.
    /// - What: validate this exact attempt at the physical dispatch boundary.
    /// - Dependencies: OwnedInternalReviewRoutes.complete and current.
    private func completeOwned(_ request: SpecCompletionRequest) async throws -> String {
        try await intake.internalRoutes.complete(request, authorizeDispatch: {
            guard self.current() else { throw CancellationError() }
        }, transport: transport)
    }
}

extension ChatPanelView {
    /// - Input: actual prepared Serve request, dispatch flag and optional exact continuing retry.
    /// - Output: the newly started real host attempt.
    /// - What: keep the existing generation path when proof is absent or retired; only the admitted busy owner can rebind.
    /// - Dependencies: AppState.beginGeneration, LegacyServeRetryOwner and intake.continueBusy.
    @MainActor func beginPreparedServeGeneration(_ prepared: DirectSendPreparationResult,
        awaitingDispatch: Bool, retryTurn: TurnPhaseCenter.Turn?,
        retryPlan: SessionBusyRetryLogic.RetryPlan? = nil) -> TurnPhaseCenter.Turn {
        let begin = {
            self.appState.beginGeneration(sessionID: prepared.sendSessionID, assistantID: prepared.assistantID,
                awaitingDispatch: awaitingDispatch, continuing: retryTurn)
        }
        if let retryTurn, let intake = prepared.serveOrchestratorIntake {
            guard let retryPlan, let original = LegacyServeRetryOwner.current,
                  original.serveOrchestrator === intake, original.turn == retryTurn,
                  original.admits(retryPlan, panel: self, agentModeOverride: nil) else {
                intake.revoke()
                return begin()
            }
            return intake.continueBusy(view: self, previous: retryTurn, logicalID: prepared.messageID, begin: begin)
        }
        return begin()
    }
}
