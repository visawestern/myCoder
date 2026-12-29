import Foundation

import MyCoderCore
import MyCoderStorage
extension MyCoderAPIServer {
    package typealias ContextPreviewCatalog = @Sendable (SendRoute) async
        -> (tools: [MCPToolDescriptor], unavailable: [String])

    /// POST /api/context-preview {"message": "..."} — runs the REAL context
    /// pipeline for a message without sending it, and returns exactly what the
    /// model would receive, split into the viewer's tabs. This is the live
    /// verification surface for the context directives (2026-11-03): one curl
    /// proves the stages, the tabs, the system instruction and the harness
    /// questions are actually assembled — no GUI automation needed.
    /// - Input: `body` — String
    /// - Output: String
    /// - What: POST /api/context-preview {"message": "..."} — runs the REAL context pipeline for a message without sending it, and returns exactly what the model would receive, split into the viewer's tabs. This is the live verification surface for the context directives (2026-11-03): one curl proves the stages, the tabs, the system instruction and the harness questions are actually assembled — no GUI automation needed.
    /// - Dependencies: `JSONSerialization.jsonObject`, `ContextPreviewService`, `Request`, `ModelParameterResolver.parameters`, `SendRouteResolver.route`, `LocalProviderLogic.load`
    package func handleContextPreview(
        body: String,
        isolation: isolated (any Actor)? = #isolation,
        catalog injected: ContextPreviewCatalog? = nil
    ) async -> String {
        let payload = await Self.contextPreviewPayload(binding: appStateBinding, body: body, catalog: injected)
        return jsonResponse(payload)
    }

    /// - Input: the read-only UI binding, requested JSON, and optional synthetic catalog.
    /// - Output: the newly assembled response dictionary, transferred to the serializer.
    /// - What: runs the preview without transferring the mutable API server between actors.
    /// - Dependencies: ContextPreviewService, previewRequest, ChatPanelView.mcpCatalog.
    private static func contextPreviewPayload(
        binding: APIServerAppStateBinding,
        body: String,
        catalog injected: ContextPreviewCatalog?
    ) async -> sending [String: Any] {
        guard await binding.currentAppState() != nil else {
            return ["error": "app not ready"]
        }
        guard let data = body.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = object["message"] as? String,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ["error": "message is required"]
        }
        // The request body may name the project to preview. Without it,
        // fall back to the currently selected workspace so the preview
        // mirrors what a send would collect (user check 2026-11-08: the
        // preview ignored the passed projectPath and always used the
        // selected workspace).
        let requestedProject = (object["projectPath"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let preview = await previewRequest(
            binding: binding, message: message, requestedProject: requestedProject, catalog: injected
        ) else {
            return ["error": "app not ready"]
        }
        var payload = await ContextPreviewService.run(preview.request)
        // Expose the resolved context window for the selected model so a
        // live curl proves which window myCoder actually applies (e.g.
        // Mercury = 1M from opencode.json, not the 200k default).
        // An optional `modelId` in the request body overrides the model
        // used for this read-only window calculation (for live checks
        // when the provider list is empty).
        let override = (object["modelId"] as? String) ?? ""
        let windowModel = override.isEmpty ? preview.model : override
        payload["contextWindow"] = windowModel == preview.model
            ? preview.limit : ContextWindowCatalog.limit(for: windowModel)
        payload["selectedModel"] = windowModel
        return payload
    }

    /// - Input: источник состояния, запрос, необязательный путь проекта и каталог MCP маршрута.
    /// - Output: параметры превью либо nil, если состояние уже недоступно.
    /// - What: снимает настройки до ожидания MCP. Флаг «все инструменты»
    ///   читает без сброса, отправка израсходует его ровно один раз.
    /// - Dependencies: ChatPanelView.turnInstruction, ContextPreviewService.
    @MainActor
    private static func previewRequest(
        binding: APIServerAppStateBinding, message: String, requestedProject: String,
        catalog: ContextPreviewCatalog?
    ) async -> (request: ContextPreviewService.Request, model: String, limit: Int)? {
        guard let appState = binding.currentAppState() else { return nil }
        let projectPath = requestedProject.isEmpty
            ? (appState.selectedWorkspace?.path ?? "")
            : requestedProject
        let model = appState.effectiveSelectedModel()
        let params = ModelParameterResolver.parameters(for: model)
        let toolRoot = appState.toolWorkingDirectory
        let route = SendRouteResolver.route(
            selectedProviderID: appState.selectedProviderID, selectedModel: model,
            serverConnected: appState.serverConnected, isACP: appState.isSelectedACPProvider,
            customProviders: appState.customProviders, localProviders: LocalProviderLogic.load(defaults: appState.defaults),
            serverProviderIDs: appState.serverProviders.map(\.id))
        let rules = params.systemPrompt ?? ""
        // Точка parity с отправкой: превью выбирает harness по тому же
        // «сообщение + план внутренней модели», что и реальный ход.
        // Черновая инструкция — до планирования; после него сборщик
        // вызывается снова и превью показывает настоящий harness.
        let agentMode = appState.agentMode
        let isProject = !projectPath.isEmpty
        let isGoalTurn = appState.selectedSession?.sessionGoal != nil
        // Окно модели и режим взаимодействия — те же, что у отправки:
        // без них превью собирало промпт и контракт большой модели в
        // режиме по умолчанию, а ход — по бюджету и режиму (книга, п. 2.3).
        let contextLimit = ContextBudgetLogic.effectiveContextLimit(
            modelID: model, providerID: appState.selectedProviderID,
            serverProviders: appState.serverProviders)
        let interactionMode = appState.settings.interactionMode
        let forceAll = appState.forceAllToolsForTurn
        let contextMode = appState.effectiveContextMode
        let enabled = appState.isPointContextEnabled
        let planner = appState.isLocalQueryPlannerEnabled
        let bridge = appState.databaseBridge
        let archive = appState.environment.promptArchive
        let sessionID = projectPath == (appState.selectedWorkspace?.path ?? "") ? appState.selectedSession?.id : nil
        // A window switch between the readiness check and this snapshot must
        // not expose the earlier window's MCP catalog to the current route.
        let discovery = if let catalog {
            await catalog(route)
        } else {
            await ChatPanelView.mcpCatalog(for: route, mcp: appState.environment.toolServices.mcp)
        }
        let history = await Task.detached(priority: .utility) { () -> [ChatHistoryBuilder.Turn] in
            guard let sessionID else { return [] }
            let messages = bridge.loadMessages(sessionId: sessionID)
            return ConversationCompactionLogic.historyForModel(messages)
                .map(ConversationCompactionLogic.dialogueMessage)
                .filter { $0.role == .user }
                .map { ChatHistoryBuilder.Turn(
                    role: "user",
                    content: AttachedFilePromptLogic.historyContent(content: $0.content, parts: $0.parts),
                    isFinished: $0.isFinished
                ) }
        }.value
        let buildInstruction: @Sendable (LocalQueryPlanResult?) -> String = { plan in
            ChatPanelView.turnInstruction(
                route: route, userRules: rules, toolRoot: toolRoot,
                isProject: isProject, agentMode: agentMode,
                message: message, localPlan: plan, priorTurns: history, archive: archive,
                isGoalTurn: isGoalTurn, contextLimitTokens: contextLimit,
                forceAllTools: forceAll, interactionMode: interactionMode,
                mcpTools: discovery.tools, mcpUnavailable: discovery.unavailable,
                contextMode: contextMode
            ).text
        }
        let request = ContextPreviewService.Request(
            message: message, projectPath: projectPath,
            isEnabled: enabled, isPlannerEnabled: planner,
            systemPrompt: buildInstruction(nil),
            skillsDirectory: MyCoderPaths.skillsDir(homeDirectory: FileManager.default.homeDirectoryForCurrentUser),
            isPlanMode: agentMode == .plan,
            systemPromptForPlan: buildInstruction
        )
        return (request, model, contextLimit)
    }
}
