import Foundation

/// One in-memory session per project so the wizard view and the local action
/// API operate on the same published state. The database remains the source of
/// truth; this cache only avoids two independent sessions racing on the same
/// append-only rows while a project is open.
@MainActor
package final class SpecWizardSessionStore {
    private var sessions: [String: SpecWizardSession] = [:]

    /// - Input: нет.
    /// - Output: пустой кэш сессий окна.
    /// - What: экземпляр принадлежит `AppUIServices` своего окна.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: путь, имя проекта, AppState.
    /// - Output: существующая или созданная сессия визарда.
    /// - What: кэширует сессию по нормализованному пути.
    /// - Dependencies: `sessions`, `ChatSession.normalizedPath`, `appState`.
    package func session(projectPath: String,
                 projectName: String,
                 appState: AppState) throws -> SpecWizardSession {
        let normalized = ChatSession.normalizedPath(projectPath)
        if let existing = sessions[normalized] {
            // Update the project name in case the folder was renamed or
            // this is a new project at the same path (replaces stale name).
            existing.projectName = projectName
            return existing
        }
        let database = try appState.databaseBridge.openProjectDatabase(for: normalized)
        let created = SpecWizardSession(
            projectPath: normalized,
            projectName: projectName,
            database: database,
            providerID: appState.selectedProviderID,
            routeProvider: { [weak appState] model, providerID in
                guard let appState else { return nil }
                let resolvedProviderID = providerID ?? appState.selectedProviderID
                let isACP = appState.customProviders.contains {
                    $0.id == resolvedProviderID && $0.type == .acp && $0.acpEnabled
                }
                let route = SendRouteResolver.route(
                    selectedProviderID: resolvedProviderID,
                    selectedModel: model,
                    serverConnected: appState.serverConnected,
                    isACP: isACP,
                    customProviders: appState.customProviders,
                    localProviders: LocalProviderLogic.load(),
                    serverProviderIDs: appState.serverProviders.map(\.id)
                )
                return SpecPlannerRoute(sendRoute: route, model: model, providerID: resolvedProviderID)
            },
            languageProvider: { [weak appState] in
                appState?.appLanguage ?? .english
            }
        )
        // Keep paired inout mutations off the session's published property.
        var draft = created.draft
        if draft.plannerModel.isEmpty {
            let current = appState.selectedModel.isEmpty
                ? appState.effectiveSelectedModel()
                : appState.selectedModel
            draft.plannerModel = current
            draft.coderModel = current
            draft.plannerProviderID = appState.selectedProviderID
            draft.coderProviderID = appState.selectedProviderID
        }
        // The app-wide provider can be a web, ACP, or MiMo serve provider that
        // the wizard cannot call directly. Drop such a preset instead of
        // showing a configured-looking setup that fails on the first turn.
        let groups = SpecWizardModelCatalog.groups(
            serverProviders: appState.serverProviders,
            customProviders: appState.customProviders,
            localProviders: LocalProviderLogic.load(defaults: appState.defaults),
            defaults: appState.defaults
        )
        SpecWizardModelCatalog.pruneUnroutableSelection(
            providerID: &draft.plannerProviderID,
            modelID: &draft.plannerModel,
            groups: groups
        )
        SpecWizardModelCatalog.pruneUnroutableSelection(
            providerID: &draft.coderProviderID,
            modelID: &draft.coderModel,
            groups: groups
        )
        created.draft = draft
        sessions[normalized] = created
        return created
    }

    /// - Input: путь проекта.
    /// - Output: закэшированная сессия или nil.
    /// - What: ищет по нормализованному пути.
    /// - Dependencies: `sessions`, `ChatSession.normalizedPath`.
    package func session(projectPath: String) -> SpecWizardSession? {
        sessions[ChatSession.normalizedPath(projectPath)]
    }

    /// - Input: путь проекта.
    /// - Output: нет.
    /// - What: удаляет сессию из кэша по нормализованному пути.
    /// - Dependencies: `sessions`, `ChatSession.normalizedPath`.
    package func evict(projectPath: String) {
        sessions.removeValue(forKey: ChatSession.normalizedPath(projectPath))
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает кэш сессий.
    /// - Dependencies: `sessions`.
    package func evictAll() {
        sessions.removeAll()
    }
}
