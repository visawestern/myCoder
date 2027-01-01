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
                                    serveOrchestrator: LegacyServeOrchestratorIntake? = nil,
                                    capturedInstruction: TurnDelivery.Instruction? = nil,
                                    capturedModelID: String? = nil, capturedContextMode: ContextMode? = nil,
                                    storedOwner: LegacyServeStoredDispatchOwner? = nil,
                                    authorize: DirectRequestDispatch.Authorization? = nil,
                                    userTimeline: TurnTimeline? = nil,
                                    send: @escaping (String) async throws -> String)
        async throws -> (finalText: String, iterationLimitReached: Bool) {
        if let authorize { try authorize() }
        let physicalOwnerCurrent = legacyToolOwnerCheck(authorize)
        let (state, model, tools, planWorkspaceRedirect) = makeSessionLoopRuntime(
            sessionID: sessionID, assistantID: assistantID, turn: turn, projectRoot: projectRoot,
            isProjectless: isProjectless, agentMode: agentMode, capturedBrowserTab: capturedBrowserTab,
            serveOrchestrator: serveOrchestrator, capturedInstruction: capturedInstruction,
            capturedModelID: capturedModelID, capturedContextMode: capturedContextMode, storedOwner: storedOwner,
            physicalOwnerCurrent: physicalOwnerCurrent)
        let (toolExecutor, approvalGate) = tools.engineAdapters()
        let repairer = toolCallRepairService(sessionID: sessionID, model: model, turnID: assistantID).engineRepairer()
        let phases = appState.environment.turnPhases
        let transport = SessionLoopTransport(firstResponse: firstText) { message in
            guard await MainActor.run(body: { phases.isActive(turn) }) else { throw CancellationError() }
            try Task.checkCancellation()
            if let authorize { try authorize() }
            return try await send(message)
        }
        let engine = TurnEngine(transport: transport, executor: toolExecutor,
                                approvals: approvalGate, repairer: repairer)
        let limit = SessionLoopOutcome()
        try await engine.run(
            TurnRequest(messages: [], model: model, toolMessageStyle: .text),
            maxIterations: DirectTurnLoopLogic.maxIterations, userTimeline: userTimeline
        ) { event in
            if let physicalOwnerCurrent, await physicalOwnerCurrent() == false { return }
            if case .finished(let reason) = event, reason == "iteration limit" {
                await MainActor.run { limit.reached = true }
            }
            await self.reduceEngineEvent(
                event, assistantID: assistantID, sessionID: sessionID,
                projectRoot: projectRoot, isProjectless: isProjectless, state: state, turn: turn,
                planWorkspaceRedirect: planWorkspaceRedirect, legacyStoredOwner: isProjectless ? storedOwner : nil,
                legacyOwnerCurrent: physicalOwnerCurrent)
        }
        return await MainActor.run { (state.finalText, limit.reached) }
    }

    /// - Input: the same physical legacy authorization used by the captured model turn.
    /// - Output: a deny-only synchronous owner check for local tools, or nil for existing callers.
    /// - What: after the sanctioned first-write transition this reads the same mutable exact receipt.
    /// - Dependencies: DirectRequestDispatch.Authorization.
    private func legacyToolOwnerCheck(_ authorize: DirectRequestDispatch.Authorization?)
        -> (@MainActor @Sendable () -> Bool)? {
        guard let authorize else { return nil }
        return {
            do {
                try authorize()
                return true
            } catch { return false }
        }
    }

    /// - Input: exact captured session, turn, project, browser key, instruction, model and context mode.
    /// - Output: local turn state, model, configured tool runtime and plan-workspace redirect.
    /// - What: configures live or captured access and local approvals in one synchronous step.
    /// - Dependencies: ProjectWebToolExecutor, LocalTurnToolRuntime, LegacyServeOrchestratorIntake.
    private func makeSessionLoopRuntime(
        sessionID: String, assistantID: String, turn: TurnPhaseCenter.Turn, projectRoot: String,
        isProjectless: Bool, agentMode: AgentMode, capturedBrowserTab: CapturedBrowserTabKey?,
        serveOrchestrator: LegacyServeOrchestratorIntake?, capturedInstruction: TurnDelivery.Instruction?,
        capturedModelID: String?, capturedContextMode: ContextMode?, storedOwner: LegacyServeStoredDispatchOwner?,
        physicalOwnerCurrent: (@MainActor @Sendable () -> Bool)?
    ) -> (DirectTurnEngineState, String, LocalTurnToolRuntime, Bool) {
        let approval = capturedInstruction != nil && capturedContextMode == .orchestrator
            && capturedModelID?.utf8.elementsEqual(serveOrchestrator?.source.model.utf8 ?? "".utf8) == true
            ? serveOrchestrator?.approval(view: self, turn: turn) : nil
        let toolAccess: () -> AccessLevel = {
            capturedContextMode == .orchestrator ? .askBeforeChanges : self.appState.effectiveAccessLevel
        }
        var executor = ProjectWebToolExecutor.bridged(
            projectRoot: projectRoot,
            accessLevel: toolAccess(),
            sessionId: sessionID,
            messageId: assistantID,
            isProjectless: isProjectless,
            tabKey: capturedBrowserTab?.wireKey(forSession: sessionID),
            planWorkspaceRedirect: agentMode == .plan,
            services: appState.environment.toolServices
        )
        if let request = messageStore.messages(in: sessionID).last(where: { $0.role == .user }) {
            executor.singleFileDeliverable = FileLengthGuardLogic.requestsSingleFile(request.content)
        }
        let searchOwner = appState.sessions.first(where: { $0.id.utf8.elementsEqual(sessionID.utf8) })
        executor.projectSearchScope = ProjectContinuationEvidence.projectSearchScope(
            session: searchOwner, registeredProjects: appState.projectRegistryEntries,
            workingDirectory: projectRoot, isProjectless: isProjectless)
        configureSessionLoopProjectlessHandoff(&executor, sessionID: sessionID, turn: turn, storedOwner: storedOwner,
            physicalOwnerCurrent: physicalOwnerCurrent)
        let state = DirectTurnEngineState()
        let model = capturedModelID ?? appState.effectiveSelectedModel()
        let tools = LocalTurnToolRuntime(
            executor: executor, state: state, presenter: ChatApprovalPresenter(view: self, turn: turn,
                delegation: approval),
            assistantID: assistantID, sessionID: sessionID, projectRoot: projectRoot,
            agentMode: agentMode, accessLevel: toolAccess,
            phases: appState.environment.turnPhases, turn: turn,
            capturedScopeCurrent: { approval?.current() == true },
            legacyDelegationTools: approval != nil ? capturedInstruction.map {
                CapturedTurnToolAdmission(contract: $0.contract)
            } : nil, physicalOwnerCurrent: physicalOwnerCurrent, legacyProjectlessOwner: storedOwner)
        let planWorkspaceRedirect = executor.planWorkspaceRedirect
        return (state, model, tools, planWorkspaceRedirect)
    }

    /// - Input: exact legacy executor, origin chat and active turn.
    /// - Output: executor with one pending folder selection and physical-write receipt.
    /// - What: preserve the same legacy binding only after the first exclusive write succeeds.
    /// - Dependencies: PendingProjectSelection, promptCreateProjectForFileWrite, commitSelectedProject.
    private func configureSessionLoopProjectlessHandoff(_ executor: inout ProjectWebToolExecutor,
                                                         sessionID: String, turn: TurnPhaseCenter.Turn,
                                                         storedOwner: LegacyServeStoredDispatchOwner?,
                                                         physicalOwnerCurrent: (@MainActor @Sendable () -> Bool)?) {
        let chosenProject = PendingProjectSelection()
        executor.projectlessWritePrompt = { suggested in
            guard physicalOwnerCurrent?() != false,
                  let root = await self.promptCreateProjectForFileWrite(
                      suggestedName: suggested, sessionID: sessionID, pending: chosenProject),
                  physicalOwnerCurrent?() != false else { return nil }
            if let storedOwner {
                guard let handoff = chosenProject.handoff,
                      storedOwner.bindPendingHandoff(handoff, root: root) else { return nil }
            }
            return root
        }
        executor.projectlessWriteSelectionCurrent = { root in
            appState.environment.turnPhases.isActive(turn) && physicalOwnerCurrent?() != false
                && self.isCurrentProjectlessWriteSelection(sessionID: sessionID, root: root, pending: chosenProject)
                && storedOwner?.permitsPendingHandoff(chosenProject.handoff, root: root) != false
        }
        executor.projectlessFirstWriteCompleted = { url in
            guard appState.environment.turnPhases.isActive(turn), !Task.isCancelled,
                  chosenProject.firstWrittenFile == nil, let generation = chosenProject.generation else { return }
            chosenProject.recordFirstWrite(url)
            if chosenProject.firstWrittenFile != nil,
               commitSelectedProject(sessionID, url: url.deletingLastPathComponent(),
                   generation: generation, pending: chosenProject) != nil,
               let handoff = chosenProject.handoff, let storedOwner {
                _ = storedOwner.adoptCommittedHandoff(handoff)
            }
        }
    }
}

/// Итог цикла сессии, который замыкание событий заполняет на главном акторе.
@MainActor
private final class SessionLoopOutcome {
    var reached = false
}
