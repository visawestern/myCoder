import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Original Serve selection and request options before any preparation await.
@MainActor
struct LegacyServeRetrySource {
    let client: MimoServeClient
    let bridge: ObjectIdentifier
    let connectionEpoch: UUID
    let provider: String
    let model: String
    let contextMode: ContextMode
    let agentMode: AgentMode
    let routing: ModelRoutingConfiguration
    let options: MessageSendOptions
    let parameters: ModelCallParameters
    let selectionEpoch: UInt64
    let workspaceVisit: UUID
    let browserPanelAtAdmission: WebBrowserPanelConfig?

    /// - Input: the live connection of the mounted app.
    /// - Output: whether the original Serve owner still owns physical dispatch.
    /// - What: do not borrow a later client, connection incarnation or visible selection.
    /// - Dependencies: AppState connection epoch, bridge and server catalog.
    func physicalCurrent(_ state: AppState) -> Bool {
        state.mimoClient === client && ObjectIdentifier(state.databaseBridge) == bridge
            && state.server.routedRoleConnectionEpoch == connectionEpoch && state.serverConnected
            && state.serverProviders.contains { $0.id.utf8.elementsEqual(provider.utf8) }
    }

    /// - Input: original captured options and current mounted panel.
    /// - Output: true if the legacy route could be reused without borrowing selected settings.
    /// - What: denial-only, no credential lookup and no new provider access.
    /// - Dependencies: existing Serve route resolver and exact captured request options.
    func matches(_ panel: ChatPanelView, agentModeOverride: AgentMode?) -> Bool {
        let state = panel.appState
        guard physicalCurrent(state),
              state.selectedProviderID.utf8.elementsEqual(provider.utf8),
              state.effectiveSelectedModel().utf8.elementsEqual(model.utf8),
              state.effectiveContextMode == contextMode, (agentModeOverride ?? state.agentMode) == agentMode,
              state.modelRoutingConfiguration == routing,
              state.sessionRecords.selectionEpoch == selectionEpoch,
              state.tabs.workspaceSelectionGeneration == workspaceVisit,
              ModelParameterResolver.parameters(for: model, defaults: state.defaults) == parameters,
              SendRouteResolver.route(selectedProviderID: provider, selectedModel: model,
                serverConnected: state.serverConnected, isACP: state.isSelectedACPProvider,
                customProviders: state.customProviders, localProviders: LocalProviderLogic.load(defaults: state.defaults),
                serverProviderIDs: state.serverProviders.map { $0.id }, credentialLookup: { _ in nil }) == .mimoServe
        else { return false }
        let currentOptions = SessionSendLogic.buildSendOptions(agentMode: agentMode,
            selectedVariant: state.selectedVariant.isEmpty ? nil : state.selectedVariant, modelID: model,
            selectedProviderID: provider, providers: state.serverProviders, customProviders: state.customProviders,
            messageID: options.messageID, accessLevel: state.effectiveAccessLevel, localProviderIDs: state.localProviderIDs)
        return options == currentOptions
    }
}

/// A legacy busy response may reuse only the original saved owner and attempt.
@MainActor
package final class LegacyServeRetryOwner {
    @TaskLocal static var current: LegacyServeRetryOwner?
    let source: LegacyServeRetrySource
    let scope: OrdinaryStoredHistoryScope
    let storedOwner: LegacyServeStoredDispatchOwner
    let turn: TurnPhaseCenter.Turn
    let serveOrchestrator: LegacyServeOrchestratorIntake?

    init(source: LegacyServeRetrySource, scope: OrdinaryStoredHistoryScope,
         storedOwner: LegacyServeStoredDispatchOwner, turn: TurnPhaseCenter.Turn,
         serveOrchestrator: LegacyServeOrchestratorIntake? = nil) {
        self.source = source
        self.scope = scope
        self.storedOwner = storedOwner
        self.turn = turn
        self.serveOrchestrator = serveOrchestrator
    }

    /// - Input: the original saved session and the current selected route.
    /// - Output: true only while the original owner remains safe for selected-route preparation.
    /// - What: hold a background retry rather than reinterpret it as a different chat's new request.
    /// - Dependencies: exact saved history scope, original route and current visible selection.
    func selectionCurrent(_ panel: ChatPanelView, agentModeOverride: AgentMode?) -> Bool {
        let id = scope.owner.sessionID
        return !Task.isCancelled && storedOwner.current() && storedOwner.scope.owner == scope.owner
            && storedOwner.scope.storage == scope.storage
            && panel.appState.selectedSession?.id.utf8.elementsEqual(id.utf8) == true
            && panel.messageStore.currentSessionID?.utf8.elementsEqual(id.utf8) == true
            && panel.isSettledOrdinaryPredecessorCurrent(scope, sessionID: id)
            && source.matches(panel, agentModeOverride: agentModeOverride)
    }

    /// - Input: actual retry plan from the original busy handler.
    /// - Output: same unfinished assistant and logical request, not a new intake.
    /// - What: check before each suspension, preparation and final retry launch.
    /// - Dependencies: current phase, original route and exact RetryPlan identifiers.
    func admits(_ plan: SessionBusyRetryLogic.RetryPlan, panel: ChatPanelView,
                agentModeOverride: AgentMode?) -> Bool {
        let phases = panel.appState.environment.turnPhases
        return phases.isActive(turn) && plan.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8)
            && turn.sessionID?.utf8.elementsEqual(plan.sessionID.utf8) == true
            && turn.assistantID?.utf8.elementsEqual(plan.assistantMessageID.utf8) == true
            && source.options.messageID?.utf8.elementsEqual(plan.messageID.utf8) == true
            && selectionCurrent(panel, agentModeOverride: agentModeOverride)
    }
}
