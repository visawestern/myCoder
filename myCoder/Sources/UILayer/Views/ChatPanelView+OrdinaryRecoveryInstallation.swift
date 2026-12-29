import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// B + H06 activation binder. Do not land before the real complete-history,
/// ledger and physical single-post recovery tests pass.
extension ChatPanelView {
    struct OrdinaryRecoveryUIFence {
        let visit: WorkspaceSceneBackendVisit
        let visitID: UUID
        let providerRevision: Int
        let routingRevision: Int
        let metadataRevision: Int
        let selectedProvider: Data
        let selectedModel: Data
    }

    /// - Input: current backend visit and provider/routing generations.
    /// - Output: per-turn recovery snapshot, not a credential or permission.
    /// - What: background sends retain their bound history; a changed visible
    ///   visit/route cannot authorize a delayed compaction.
    /// - Dependencies: AppState backend visit and catalog/routing revisions.
    @MainActor
    func captureOrdinaryRecoveryUIFence() -> OrdinaryRecoveryUIFence {
        Self.captureOrdinaryRecoveryUIFence(state: appState)
    }

    /// - Input: exact backend state supplied by the installed panel.
    /// - Output: immutable route and visit receipt for the ordinary helper.
    /// - What: uses the same current state in every caller, including tests.
    /// - Dependencies: AppState.
    @MainActor
    static func captureOrdinaryRecoveryUIFence(state appState: AppState) -> OrdinaryRecoveryUIFence {
        .init(visit: appState.workspaceSceneBackendVisit, visitID: UUID(),
            providerRevision: appState.providerCatalogRevision, routingRevision: appState.modelRoutingRevision,
            metadataRevision: appState.modelMetadataRevision,
            selectedProvider: Data(appState.selectedProviderID.utf8),
            selectedModel: Data(appState.effectiveSelectedModel().utf8))
    }

    /// - Input: actual prepared full durable history and captured current
    ///   phase/store, before-await visit/route.
    /// - Output: actual ordinary transport session, not a route heuristic.
    /// - What: each physical request checks B's exact original prefix; recovery
    ///   additionally checks visit/catalog/routing and provider identity.
    /// - Dependencies: OrdinaryDirectHistoryPhysicalLayout and H06 transport.
    @MainActor
    func installedOrdinaryCompactionSession(admission: DirectOpenAIHistoryAdmission,
                                            prepared: PreparedOrdinaryDirectHistory?,
                                            fence: OrdinaryRecoveryUIFence,
                                            phases: TurnPhaseCenter) -> OrdinaryDirectCompactionSession? {
        Self.installedOrdinaryCompactionSession(admission: admission, prepared: prepared, fence: fence,
            phases: phases, appState: appState, messageStore: messageStore)
    }

    /// - Input: captured admission, real H05 prepared history and its UI state.
    /// - Output: ordinary compaction session only for captured ordinary direct.
    /// - What: shares the production helper with synthetic owner-bound tests;
    ///   no injected authorization, route, provider, capacity or archive flag.
    /// - Dependencies: H05 dispatch and exact recovery visit validation.
    @MainActor
    static func installedOrdinaryCompactionSession(admission: DirectOpenAIHistoryAdmission,
                                                   prepared: PreparedOrdinaryDirectHistory?,
                                                   fence: OrdinaryRecoveryUIFence,
                                                   phases: TurnPhaseCenter, appState: AppState,
                                                   messageStore: MessageStore) -> OrdinaryDirectCompactionSession? {
        guard case .ordinary(let input) = admission, let prepared,
              appState.databaseBridge === prepared.binding.bridge,
              appState.environment.turnPhases === phases,
              prepared.matchesCapturedAdmission(input, store: messageStore, phases: phases)
        else { return nil }
        // A connection can have been reopened underneath the same bridge.
        // A presentation binding alone cannot admit that storage generation.
        do { try prepared.admitDispatch(store: messageStore, phases: phases) }
        catch { return nil }
        let validator = OrdinaryDirectHistoryPhysicalLayout(projection: prepared.projection)
        return .init(chatID: Data(prepared.binding.owner.sessionID.utf8),
            turnID: prepared.binding.turn.ordinaryWireAttemptID, visitID: fence.visitID,
            layout: { validator.layout(for: $0) }, authorizeRecovery: { target in
                try prepared.admitDispatch(store: messageStore, phases: phases)
                guard appState.workspaceSceneBackendVisit == fence.visit,
                      appState.providerCatalogRevision == fence.providerRevision,
                      appState.modelRoutingRevision == fence.routingRevision,
                      appState.modelMetadataRevision == fence.metadataRevision,
                      appState.effectiveContextMode == .normal,
                      appState.modelRoutingConfiguration.mode != .perRole,
                      Data(appState.selectedProviderID.utf8) == fence.selectedProvider,
                      Data(appState.effectiveSelectedModel().utf8) == fence.selectedModel
                else { throw DirectRouteInvalidated() }
                try DirectRequestDispatch.validate(target, custom: appState.customProviders,
                    local: LocalProviderLogic.load(defaults: appState.defaults))
            }, quotaProviders: appState.customProviders, quotaDefaults: appState.defaults,
            archive: OrdinaryCompactionArchiveSessionBinding(prepared: prepared))
    }

    /// - Input: refused admission, original attempt and current panel state.
    /// - Output: retire only the captured phase; never write a generic body.
    /// - What: recheck exact owner before unbinding; stale storage or observer
    ///   reentrancy cannot send a failure row into a replacement database.
    /// - Dependencies: H05 admission, exact presentation binding, phase center.
    @MainActor
    static func retireOrdinaryPreparationRefusal(admission: DirectOpenAIHistoryAdmission,
                                                 prepared: PreparedOrdinaryDirectHistory?,
                                                 turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                                                 appState: AppState, messageStore: MessageStore,
                                                 reason: String) {
        let ownerCurrent: Bool
        if case .ordinary(let input) = admission, let prepared, prepared.binding.turn == turn,
           appState.databaseBridge === prepared.binding.bridge, appState.environment.turnPhases === phases,
           prepared.matchesCapturedAdmission(input, store: messageStore, phases: phases) {
            do {
                try prepared.admitDispatch(store: messageStore, phases: phases)
                ownerCurrent = true
            } catch { ownerCurrent = false }
        } else { ownerCurrent = false }
        if let prepared, prepared.binding.turn == turn {
            messageStore.unbindOrdinaryWirePresentation(prepared.binding)
        }
        // No H05 terminal checkpoint exists. Even a current owner can change
        // synchronously during unbinding, so never enter generic row delivery.
        if ownerCurrent, appState.environment.turnPhases === phases {
            _ = appState.endGeneration(turn, phase: .failed(reason: reason))
        } else {
            _ = phases.move(to: .failed(reason: reason), for: turn)
        }
    }

    /// - Input: synchronous picker change and current exact visible chat.
    /// - Output: installed ordinary-direct admission, or nil for legacy route.
    /// - What: skip lossy visible-feed auto summary on model switch only for
    ///   installed real B + H06 capability. No API-key lookup.
    /// - Dependencies: DirectRequestDispatch and ordinary runtime.
    @MainActor
    func installedOrdinaryModelSwitchAdmission(newModel: String) -> OrdinaryCompactionLegacyGate.Admission? {
        guard appState.effectiveContextMode == .normal, appState.modelRoutingConfiguration.mode != .perRole,
              let session = messageStore.currentSessionID, !session.isEmpty,
              !newModel.isEmpty, Data(newModel.utf8) == Data(appState.effectiveSelectedModel().utf8)
        else { return nil }
        let provider = appState.selectedProviderID
        let custom = appState.customProviders
        let local = LocalProviderLogic.load(defaults: appState.defaults)
        let endpoint: String
        if let match = local.first(where: { Data($0.id.utf8) == Data(provider.utf8) }) {
            endpoint = "\(match.apiBaseURL)/v1"
        } else if let match = custom.first(where: { Data($0.id.utf8) == Data(provider.utf8) }) {
            endpoint = match.baseURL
        } else { return nil }
        let target = RotationTarget(providerID: provider, baseURL: endpoint, apiKey: nil, model: newModel)
        do { try DirectRequestDispatch.validate(target, custom: custom, local: local) }
        catch { return nil }
        let capture = OrdinaryCompactionLegacyGate.Capture(mode: .normal, routeKind: .directOpenAICompatible,
            perRoleRouting: false, sessionID: Data(session.utf8), providerID: Data(provider.utf8),
            modelID: Data(newModel.utf8), endpoint: Data(endpoint.utf8), visitID: UUID(), routeEpochID: UUID())
        return .init(captured: capture, current: capture, path: .fullHistoryWithBoundedRecovery(capture))
    }
}
