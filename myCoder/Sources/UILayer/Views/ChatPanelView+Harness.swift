import Foundation

extension ChatPanelView {
    /// Системная инструкция хода: harness под конкретный запрос.
    ///
    /// - Input: `route` — транспорт; `userRules` — правила провайдера и
    ///   параметры модели; `toolRoot` — корень проекта для инструментов;
    ///   `isProject` — открыт ли проект; `agentMode` — режим агента;
    ///   `message` — запрос пользователя; `localPlan` — план внутренней
    ///   модели; `priorTurns` — прежние ходы чата; `isGoalTurn` — ход
    ///   внутри автономной цели; `archive` — архив промптов окружения.
    /// - Output: `TurnDelivery.Instruction` — текст инструкции и разметка
    ///   блоков для журнала сборки контекста.
    /// - What: выбирает harness по «запрос + план + предыдущий запрос».
    ///   Предыдущий запрос нужен «продолжай»: продолжение наследует форму
    ///   прежней задачи (правки или только чтение).
    /// - Dependencies: `TurnDelivery.build`, `HarnessDecisionLogic.previousRequest`.
    nonisolated package static func turnInstruction(
        route: SendRoute,
        userRules: String,
        toolRoot: String,
        isProject: Bool,
        agentMode: AgentMode,
        message: String,
        localPlan: LocalQueryPlanResult?,
        priorTurns: [ChatHistoryBuilder.Turn],
        archive: PromptArchiveService,
        isGoalTurn: Bool = false,
        contextLimitTokens: Int = 0,
        forceAllTools: Bool = false,
        interactionMode: PromptInteractionMode = .askWhenUncertain,
        mcpTools: [MCPToolDescriptor] = [],
        mcpUnavailable: [String] = [],
        contextMode: ContextMode? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> TurnDelivery.Instruction {
        TurnDelivery.build(
            route: route,
            userRules: userRules,
            projectRoot: toolRoot,
            isProject: isProject,
            agentMode: agentMode,
            contextLimitTokens: contextLimitTokens,
            forceAllTools: forceAllTools,
            interactionMode: interactionMode,
            homeDirectory: homeDirectory,
            message: message,
            localPlan: localPlan,
            previousRequest: HarnessDecisionLogic.previousRequest(
                turns: priorTurns, current: message),
            isGoalTurn: isGoalTurn,
            archive: .automatic(archive),
            mcpTools: mcpTools,
            mcpUnavailable: mcpUnavailable,
            contextMode: contextMode
        )
    }

    /// - Input: нет.
    /// - Output: запрос полного набора для одного хода.
    /// - What: сбрасывает флаг до следующей отправки.
    /// - Dependencies: AppState.
    @MainActor
    package func takeAllToolsRequest() -> Bool {
        guard appState.forceAllToolsForTurn else { return false }
        appState.forceAllToolsForTurn = false
        return true
    }

    /// - Input: окончательный контракт и чат исходящего сообщения.
    /// - Output: строки журнала и при необходимости карточка в чате.
    /// - What: публикует доступные инструменты и предупреждает о невозможности
    ///   выполнить явный запрос делегирования до первого запроса к провайдеру.
    /// - Dependencies: ChatConsoleLog, TurnNoticeBuilder, messageStore.
    @MainActor
    package func announceContract(_ contract: TurnToolContract, sessionID: String?) async {
        guard let id = sessionID ?? messageStore.currentSessionID ?? appState.selectedSession?.id else { return }
        if contract.delegationUnavailable {
            let notice: String
            if let mode = contract.delegationBlockedByMode {
                notice = L.t("Delegation is disabled in %@ mode. Switch to %@ to use subagents.",
                             mode.displayName, AgentMode.build.displayName)
            } else {
                notice = L.t("Delegation is unavailable on this provider: the work runs in this agent without subagents.")
            }
            messageStore.append(TurnNoticeBuilder.warningNotice(notice), to: id)
        }
        for line in contract.consoleLines { await appState.environment.console.record(id, line) }
    }
}
