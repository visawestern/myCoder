import Foundation

/// M1 model router state on `AppState`: loading/saving the routing
/// configuration (project default + chat override), building the transport
/// context snapshot, and the executed-route journal shown in the panel.
extension AppState {

    /// Keep route settings and evidence in the same defaults domain as this AppState.
    package var modelRoutingStore: ModelRoutingStore { ModelRoutingStore(defaults: defaults) }
    package var modelRouteJournalStore: ModelRouteJournalStore { ModelRouteJournalStore(defaults: defaults) }

    /// Snapshot of every provider catalog the role resolver needs. Values
    /// only — no credentials are copied out of their secure stores.
    ///
    /// Вход: режим агента (для serve/ACP agent-поля). Выход: контекст.
    /// Зависимости: `LocalProviderLogic`, `WebProviderConnectivity`.
    /// - Input: `agentMode` — AgentMode?
    /// - Output: RoleTransportContext
    /// - What: Snapshot of every provider catalog the role resolver needs. Values only — no credentials are copied out of their secure stores.
    /// - Dependencies: `AgentMode`, `RoleTransportContext`, `LocalProviderLogic.load`
    package func roleTransportContext(agentMode: AgentMode? = nil) -> RoleTransportContext {
        let bridge = databaseBridge
        let domain = RoleRequestDomain(defaults: defaults, credentialLookup: { provider in
            bridge.getProviderAPIKey(providerId: provider.id) ?? (provider.apiKey.isEmpty ? nil : provider.apiKey)
        }, diagnostics: environment.requestDiagnostics)
        return RoleTransportContext(
            customProviders: customProviders,
            localProviders: LocalProviderLogic.load(defaults: defaults),
            serverProviders: serverProviders,
            serverConnected: serverConnected,
            serverPort: serverPort,
            agentMode: agentMode ?? self.agentMode,
            quotaGate: environment.quotaGate, requestDomain: domain
        )
    }

    /// The composer's current selection as the primary assignment every
    /// unassigned role falls back to.
    ///
    /// Вход: нет (читает текущий выбор). Выход: `ModelAssignment`.
    /// Зависимости: `effectiveSelectedModel`, `ModelCallParametersStore`.
    /// - Input: нет
    /// - Output: ModelAssignment
    /// - What: The composer's current selection as the primary assignment every unassigned role falls back to.
    /// - Dependencies: `ModelAssignment`, `ModelParameterResolver.parameters`
    package func primaryModelAssignment() -> ModelAssignment {
        let model = effectiveSelectedModel()
        return ModelAssignment(
            providerID: selectedProviderID,
            modelID: model,
            parameters: ModelParameterResolver.parameters(for: model, defaults: defaults, providers: customProviders)
        )
    }

    /// Vision capability of a model from the REAL catalog: manual override →
    /// provider metadata → bundled catalog. `nil` means "not reported" and is
    /// never treated as a name-based guess (M1 contract).
    ///
    /// Вход: назначение. Выход: true/false/nil.
    /// Зависимости: `ModelMetadataResolver`, `ModelMetadataStore`,
    /// `ProviderSettingsLogic`.
    /// - Input: `assignment` — ModelAssignment
    /// - Output: Bool?
    /// - What: Vision capability of a model from the REAL catalog: manual override → provider metadata → bundled catalog. `nil` means "not reported" and is never treated as a name-based guess (M1 contract).
    /// - Dependencies: `ModelAssignment`, `ModelMetadataResolver.resolve`, `ProviderSettingsLogic.model`, `ModelMetadataStore.override`
    package func catalogVisionSupport(for assignment: ModelAssignment) -> Bool? {
        ModelMetadataResolver.resolve(
            modelID: assignment.modelID,
            providerID: assignment.providerID,
            serverModel: ProviderSettingsLogic.model(
                for: assignment.modelID,
                in: serverProviders,
                providerID: assignment.providerID
            ),
            override: ModelMetadataStore.override(
                providerID: assignment.providerID,
                modelID: assignment.modelID
            )
        )?.capabilities?.vision
    }

    /// Loads the routing configuration for a project/chat pair: chat override
    /// first, then the project default, then the empty single-model config.
    /// Also refreshes the executed-route journal for that chat.
    ///
    /// Вход: корень проекта, id чата. Выход: нет (обновляет published-состояние).
    /// Зависимости: `ModelRoutingStore`, `ModelRouteJournalStore`.
    @MainActor
    /// - Input: `projectRoot` — String, `sessionID` — String?
    /// - Output: нет
    /// - What: Loads the routing configuration for a project/chat pair: chat override first, then the project default, then the empty single-model config. Also refreshes the executed-route journal for that chat.
    /// - Dependencies: `ModelRoutingStore`, `ModelRoutingConfiguration`
    package func loadModelRouting(projectRoot: String, sessionID: String?) {
        let stored = modelRoutingStore.configuration(projectRoot: projectRoot, sessionID: sessionID)
        modelRoutingConfiguration = stored ?? ModelRoutingConfiguration()
        modelRouteJournal = modelRouteJournalStore.entries(sessionID: sessionID)
    }

    /// Persists the edited configuration to the selected scope (chat override
    /// or project default). Mode switches never discard role assignments.
    ///
    /// Вход: текущая `modelRoutingConfiguration`, область (`modelRoutingScopeIsChat`).
    /// Выход: запись в UserDefaults, bump ревизии для UI.
    /// Зависимости: `ModelRoutingStore`.
    @MainActor
    /// - Input: `projectRoot` — String, `sessionID` — String?
    /// - Output: нет
    /// - What: Persists the edited configuration to the selected scope (chat override or project default). Mode switches never discard role assignments.
    /// - Dependencies: `ModelRoutingStore`
    package func saveModelRouting(projectRoot: String, sessionID: String?) {
        let store = modelRoutingStore
        if modelRoutingScopeIsChat, let sessionID, !sessionID.isEmpty {
            store.saveChat(modelRoutingConfiguration, sessionID: sessionID)
        } else {
            store.saveProject(modelRoutingConfiguration, projectRoot: projectRoot)
        }
        modelRoutingRevision += 1
    }

    /// Appends one executed node to the chat journal and refreshes the panel.
    ///
    /// Вход: запись узла. Выход: нет.
    /// Зависимости: `ModelRouteJournalStore`.
    @MainActor
    /// - Input: `entry` — TurnRouteJournalEntry
    /// - Output: нет
    /// - What: Appends one executed node to the chat journal and refreshes the panel.
    /// - Dependencies: `TurnRouteJournalEntry`
    package func recordRouteJournalEntry(_ entry: TurnRouteJournalEntry) {
        modelRouteJournalStore.append(entry)
        if let sessionID = entry.sessionID,
           sessionID == selectedSession?.id {
            modelRouteJournal = modelRouteJournalStore.entries(sessionID: sessionID)
        }
    }

    /// - Input: the current route, primary model and app language.
    /// - Output: localized assignment hint or count of ready roles.
    /// - What: count roles with either a dedicated model or a primary fallback.
    /// - Dependencies: ModelRoutingLabelLogic, TurnRouteGraph, ModelRoutingPanelLogic.
    @MainActor
    package func modelRoutingShortLabel() -> String {
        switch modelRoutingConfiguration.mode {
        case .single:
            let assignment = primaryModelAssignment()
            return ModelRoutingLabelLogic.single(model: assignment.modelID, language: appLanguage)
        case .perRole:
            // S12: роль без своего назначения работает на основной модели —
            // она тоже готова. Раньше считались только явные назначения
            // («Маршруты: 0» при шести ролях с моделью).
            let roles = TurnRouteGraph.build(
                agentMode: agentMode,
                disabledRoles: modelRoutingConfiguration.disabledRoles
            ).initialRoles
            let ready = ModelRoutingPanelLogic.readyRoleCount(
                configuration: modelRoutingConfiguration,
                primary: primaryModelAssignment(),
                roles: roles
            )
            return ModelRoutingLabelLogic.perRole(ready: ready, total: roles.count, language: appLanguage)
        }
    }

    /// Whether the resolved chain sends data to more than one provider — the
    /// composer shows an explicit cross-provider warning before the first send.
    @MainActor
    /// - Input: нет
    /// - Output: Bool
    /// - What: Whether the resolved chain sends data to more than one provider — the composer shows an explicit cross-provider warning before the first send.
    /// - Dependencies: `ModelRouteResolver`
    package func modelRoutingUsesMultipleProviders() -> Bool {
        ModelRouteResolver(
            configuration: modelRoutingConfiguration,
            primary: primaryModelAssignment()
        ).usesMultipleProviders
    }
}
