import Foundation

extension ChatPanelView {
    /// Системная инструкция хода: harness под конкретный запрос.
    ///
    /// - Input: `route` — транспорт; `userRules` — правила провайдера и
    ///   параметры модели; `toolRoot` — корень проекта для инструментов;
    ///   `isProject` — открыт ли проект; `agentMode` — режим агента;
    ///   `message` — запрос пользователя; `localPlan` — план внутренней
    ///   модели; `priorTurns` — прежние ходы чата; `isGoalTurn` — ход
    ///   внутри автономной цели.
    /// - Output: `TurnDelivery.Instruction` — текст инструкции и разметка
    ///   блоков для журнала сборки контекста.
    /// - What: выбирает harness по «запрос + план + предыдущий запрос».
    ///   Предыдущий запрос нужен «продолжай»: продолжение наследует форму
    ///   прежней задачи (правки или только чтение).
    /// - Dependencies: `TurnDelivery.build`, `HarnessDecisionLogic.previousRequest`.
    package static func turnInstruction(
        route: SendRoute,
        userRules: String,
        toolRoot: String,
        isProject: Bool,
        agentMode: AgentMode,
        message: String,
        localPlan: LocalQueryPlanResult?,
        priorTurns: [ChatHistoryBuilder.Turn],
        isGoalTurn: Bool = false,
        contextLimitTokens: Int = 0,
        forceAllTools: Bool = false,
        interactionMode: PromptInteractionMode = .askWhenUncertain,
        mcpTools: [MCPToolDescriptor] = [],
        mcpUnavailable: [String] = []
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
            message: message,
            localPlan: localPlan,
            previousRequest: HarnessDecisionLogic.previousRequest(
                turns: priorTurns, current: message),
            isGoalTurn: isGoalTurn,
            mcpTools: mcpTools,
            mcpUnavailable: mcpUnavailable
        )
    }

    /// - Input: текст запроса, инструменты контракта хода, id сессии (может
    ///   быть неизвестен до создания сессии).
    /// - Output: нет.
    /// - What: если просили субагента/ревьюера, а `task` нет в контракте,
    ///   пишет честное предупреждение в чат ДО начала работы, а не выполняет
    ///   запрос молча одним агентом (книга, п. 1.4).
    /// - Dependencies: `TaskHarnessCues`, `TurnNoticeBuilder`, `messageStore`.
    @MainActor
    package func warnIfDelegationUnavailable(message: String,
                                             tools: [WebEmulatedTool],
                                             sessionID: String?) {
        guard TaskHarnessCues(message: message).delegation,
              !tools.contains(.task),
              let sessionID else { return }
        messageStore.append(TurnNoticeBuilder.warningNotice(
            L.t("Delegation is unavailable on this provider: the work runs in this agent without subagents.")),
            to: sessionID)
    }
}
