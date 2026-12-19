import Foundation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// Локальный цикл инструментов для провайдера, который сам держит
    /// историю сессии (MiMo Serve), через общий `TurnEngine` (книга, п. 2.2).
    ///
    /// Раньше этот путь гонял свой цикл (отдельный `AgentToolLoopLogic`, теперь удалён): без
    /// plan-политики и границы проекта на карточке, без ремонта, учёта
    /// подтверждений плана и времени по этапам. Теперь одобрения, исполнение,
    /// события и итог — те же, что у прямого OpenAI-совместимого хода.
    ///
    /// - Input: первый ответ сервера, сессия, id сообщения, корень проекта,
    ///   флаг «без проекта», режим и отправка следующего сообщения сессии.
    /// - Output: последний текст модели и признак «упёрлись в лимит шагов».
    /// - What: строит исполнитель и адаптеры движка, прогоняет ход и
    ///   применяет события тем же редьюсером, что и DirectOpenAI.
    /// - Dependencies: `SessionLoopTransport`, `TurnEngine`, `engineApproval`,
    ///   `engineExecute`, `reduceEngineEvent`, `repairToolCalls`.
    package func runSessionToolLoop(firstText: String,
                                    sessionID: String,
                                    assistantID: String,
                                    projectRoot: String,
                                    isProjectless: Bool,
                                    agentMode: AgentMode,
                                    send: @escaping (String) async throws -> String)
        async throws -> (finalText: String, iterationLimitReached: Bool) {
        var executor = ProjectWebToolExecutor.bridged(
            projectRoot: projectRoot,
            accessLevel: appState.effectiveAccessLevel,
            sessionId: sessionID,
            messageId: assistantID,
            isProjectless: isProjectless,
            tabKey: browserToolTabKey,
            planWorkspaceRedirect: agentMode == .plan
        )
        executor.projectlessWritePrompt = { suggested in
            await self.promptCreateProjectForFileWrite(suggestedName: suggested, sessionID: sessionID)
        }
        let state = DirectTurnEngineState()
        let model = appState.effectiveSelectedModel()
        let toolExecutor = ChatTurnToolExecutor { call in
            await self.engineExecute(call, executor: executor, sessionID: sessionID, state: state)
        }
        let approvalGate = ChatTurnApprovalGate { call, afterExternalRead in
            await self.engineApproval(
                for: call, executor: executor, assistantID: assistantID,
                projectRoot: projectRoot, agentMode: agentMode,
                modelContext: state.finalText, afterExternalRead: afterExternalRead, state: state)
        }
        let repairer = ChatTurnToolCallRepairer { response, finishReason, conversation in
            await self.repairToolCalls(
                response: response, finishReason: finishReason, conversation: conversation,
                context: ToolCallRepairContext(sessionID: sessionID, model: model, turnID: assistantID)).calls
        }
        let engine = TurnEngine(
            transport: SessionLoopTransport(firstResponse: firstText, send: send),
            executor: toolExecutor, approvals: approvalGate, repairer: repairer)
        let limit = SessionLoopOutcome()
        try await engine.run(
            TurnRequest(messages: [], model: model, toolMessageStyle: .text),
            maxIterations: DirectTurnLoopLogic.maxIterations
        ) { event in
            if case .finished(let reason) = event, reason == "iteration limit" {
                await MainActor.run { limit.reached = true }
            }
            await self.reduceEngineEvent(
                event, assistantID: assistantID, sessionID: sessionID,
                projectRoot: projectRoot, isProjectless: isProjectless, state: state)
        }
        return await MainActor.run { (state.finalText, limit.reached) }
    }
}

/// Итог цикла сессии, который замыкание событий заполняет на главном акторе.
@MainActor
private final class SessionLoopOutcome {
    var reached = false
}
