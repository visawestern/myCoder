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
    /// - Dependencies: `SessionLoopTransport`, `TurnEngine`, `LocalTurnToolRuntime`,
    ///   `reduceEngineEvent`, `toolCallRepairService`.
    package func runSessionToolLoop(firstText: String,
                                    sessionID: String,
                                    assistantID: String,
                                    turn: TurnPhaseCenter.Turn,
                                    projectRoot: String,
                                    isProjectless: Bool,
                                    agentMode: AgentMode,
                                    capturedBrowserTab: CapturedBrowserTabKey?,
                                    userTimeline: TurnTimeline? = nil,
                                    send: @escaping (String) async throws -> String)
        async throws -> (finalText: String, iterationLimitReached: Bool) {
        var executor = ProjectWebToolExecutor.bridged(
            projectRoot: projectRoot,
            accessLevel: appState.effectiveAccessLevel,
            sessionId: sessionID,
            messageId: assistantID,
            isProjectless: isProjectless,
            tabKey: capturedBrowserTab?.wireKey(forSession: sessionID),
            planWorkspaceRedirect: agentMode == .plan,
            services: appState.environment.toolServices
        )
        let searchOwner = appState.sessions.first(where: { $0.id.utf8.elementsEqual(sessionID.utf8) })
        executor.projectSearchScope = ProjectContinuationEvidence.projectSearchScope(
            session: searchOwner, registeredProjects: appState.projectRegistryEntries,
            workingDirectory: projectRoot, isProjectless: isProjectless)
        executor.projectlessWritePrompt = { suggested in
            await self.promptCreateProjectForFileWrite(suggestedName: suggested, sessionID: sessionID)
        }
        let state = DirectTurnEngineState()
        let model = appState.effectiveSelectedModel()
        let tools = LocalTurnToolRuntime(
            executor: executor, state: state, presenter: ChatApprovalPresenter(view: self, turn: turn),
            assistantID: assistantID, sessionID: sessionID, projectRoot: projectRoot,
            agentMode: agentMode, accessLevel: { self.appState.effectiveAccessLevel },
            phases: appState.environment.turnPhases, turn: turn)
        let planWorkspaceRedirect = executor.planWorkspaceRedirect
        let (toolExecutor, approvalGate) = tools.engineAdapters()
        let repairer = toolCallRepairService(sessionID: sessionID, model: model, turnID: assistantID).engineRepairer()
        let phases = appState.environment.turnPhases
        let transport = SessionLoopTransport(firstResponse: firstText) { message in
            guard await MainActor.run(body: { phases.isActive(turn) }) else { throw CancellationError() }
            try Task.checkCancellation()
            return try await send(message)
        }
        let engine = TurnEngine(transport: transport, executor: toolExecutor,
                                approvals: approvalGate, repairer: repairer)
        let limit = SessionLoopOutcome()
        try await engine.run(
            TurnRequest(messages: [], model: model, toolMessageStyle: .text),
            maxIterations: DirectTurnLoopLogic.maxIterations, userTimeline: userTimeline
        ) { event in
            if case .finished(let reason) = event, reason == "iteration limit" {
                await MainActor.run { limit.reached = true }
            }
            await self.reduceEngineEvent(
                event, assistantID: assistantID, sessionID: sessionID,
                projectRoot: projectRoot, isProjectless: isProjectless, state: state, turn: turn,
                planWorkspaceRedirect: planWorkspaceRedirect)
        }
        return await MainActor.run { (state.finalText, limit.reached) }
    }
}

/// Итог цикла сессии, который замыкание событий заполняет на главном акторе.
@MainActor
private final class SessionLoopOutcome {
    var reached = false
}
