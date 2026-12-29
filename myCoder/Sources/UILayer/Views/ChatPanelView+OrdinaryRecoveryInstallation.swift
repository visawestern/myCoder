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
    func installedOrdinaryCompactionSession(prepared: PreparedOrdinaryDirectHistory,
                                            fence: OrdinaryRecoveryUIFence,
                                            phases: TurnPhaseCenter) -> OrdinaryDirectCompactionSession {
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
            }, quotaProviders: appState.customProviders, quotaDefaults: appState.defaults)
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
