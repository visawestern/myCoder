import Foundation
import Synchronization

import MyCoderCore

/// Вызов, подготовленный к решению: ошибка проверки, отказ режима или
/// карточка одобрения.
package struct PreparedLocalToolCall {
    package let call: WebToolCall
    package let callID: String
    package let validationError: WebToolValidationError?
    package let approval: PendingToolApproval?
    /// Set in plan mode for mutating tools: the call is refused without a
    /// user prompt, and this reason is reported back to the model.
    package let denialReason: String?

    package var argsSummary: String {
        call.arguments.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }
}

/// Показ решений пользователю (книга, п. 3.1): вью показывает карточки и
/// вопросы и возвращает вердикт; исполнения инструментов в вью нет.
@MainActor
package protocol TurnApprovalPresenter {
    /// - Input: карточки одобрения и id сообщения хода.
    /// - Output: нет.
    /// - What: регистрирует карточки в чате (уведомление, звук).
    /// - Dependencies: нет.
    func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String)

    /// - Input: карточка и id сообщения.
    /// - Output: true — пользователь разрешил.
    /// - What: ждёт вердикт пользователя по показанной карточке.
    /// - Dependencies: нет.
    func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool

    /// - Input: вопрос модели пользователю или nil (скрыть).
    /// - Output: нет.
    /// - What: показывает интерактивный вопрос над полем ввода.
    /// - Dependencies: нет.
    func presentQuestion(_ pending: PendingQuestionRequest?)
}

/// Инструменты локального хода (книга, п. 3.1): подготовка, решение и
/// исполнение вызова живут в Services, вью только показывает карточки.
/// Один экземпляр — один ход: одобрения, кэш повторов и фаза в его
/// `DirectTurnEngineState`.
@MainActor
package final class LocalTurnToolRuntime {
    /// Итог запроса доступа к папке вне проекта.
    package enum OutOfProjectAccessOutcome {
        case allowed(grantedRoots: [String])
        case denied(message: String)
        case notApplicable
    }

    package let executor: ProjectWebToolExecutor
    package let state: DirectTurnEngineState
    private let presenter: any TurnApprovalPresenter
    private let assistantID: String
    private let sessionID: String?
    private let projectRoot: String
    private let agentMode: AgentMode
    /// Уровень доступа читается в момент решения: пользователь может
    /// поменять его посреди хода.
    private let accessLevel: () -> AccessLevel
    /// Центр фаз приложения: индикатор «ждёт подтверждения».
    private let phases: TurnPhaseCenter
    private let turn: TurnPhaseCenter.Turn?
    private let repeatOwnerID = UUID()

    /// - Input: исполнитель проекта, состояние хода, показ решений, id
    ///   сообщения и сессии, корень проекта, режим, текущий уровень доступа
    ///   и центр фаз приложения.
    /// - Output: среда инструментов хода.
    /// - What: связывает решение и исполнение одного хода.
    /// - Dependencies: нет.
    package init(executor: ProjectWebToolExecutor, state: DirectTurnEngineState,
                 presenter: any TurnApprovalPresenter, assistantID: String, sessionID: String?,
                 projectRoot: String, agentMode: AgentMode, accessLevel: @escaping () -> AccessLevel,
                 phases: TurnPhaseCenter, turn: TurnPhaseCenter.Turn? = nil) {
        self.executor = executor
        self.state = state
        self.presenter = presenter
        self.assistantID = assistantID
        self.sessionID = sessionID
        self.projectRoot = projectRoot
        self.agentMode = agentMode
        self.accessLevel = accessLevel
        self.phases = phases
        self.turn = turn
        state.repeatCache.bind(ownerID: repeatOwnerID)
    }

    /// - Input: нет.
    /// - Output: исполнитель и гейт одобрений для `TurnEngine`.
    /// - What: адаптеры движка поверх этой среды; граница внешних чтений —
    ///   корень исполнителя, как и в его `run` (книга, п. 8.2).
    /// - Dependencies: `ChatTurnToolExecutor`, `ChatTurnApprovalGate`.
    package func engineAdapters(capturePhysicalReadEvidence: Bool = false)
        -> (executor: ChatTurnToolExecutor, approvals: ChatTurnApprovalGate) {
        (ChatTurnToolExecutor(projectRoot: executor.projectRoot,
            executeOutcome: { call in await self.executeOutcome(call, capturePhysicalReadEvidence: capturePhysicalReadEvidence) }),
         ChatTurnApprovalGate { call, afterExternalRead in
             await self.approve(call, afterExternalRead: afterExternalRead)
         })
    }

    /// - Input: вызов и признак «ход уже читал внешний источник» (п. 8.2).
    /// - Output: вердикт «разрешить/отказать с причиной».
    /// - What: plan-режим, проверка аргументов, граница проекта (карточка
    ///   доступа), карточка одобрения; одобренные вызовы запоминаются для
    ///   исполнения.
    /// - Dependencies: `LocalToolCallPreparation`, `TurnApprovalPresenter`,
    ///   `TurnPhaseCenter`.
    package func approve(_ call: WebToolCall, afterExternalRead: Bool) async -> TurnApprovalVerdict {
        if let turn, !phases.isActive(turn) { return .deny(reason: "cancelled") }
        let level = accessLevel()
        let prepared = LocalToolCallPreparation.prepare(
            [call], modelContext: state.finalText, projectRoot: projectRoot,
            projectSearchScope: executor.effectiveProjectSearchScope,
            accessLevel: level, agentMode: agentMode, afterExternalRead: afterExternalRead,
            mcp: executor.mcpRuntime)
        guard let item = prepared.first else {
            return .deny(reason: "error: the call was not prepared")
        }
        if case .pathEscapesProject = item.validationError {
            // Карточка доступа регистрируется ДО ожидания вердикта: иначе
            // ожидание ждёт карточку, которую никто не показал (F10).
            if let approval = item.approval {
                if let turn { phases.move(to: .awaitingApproval(tool: call.name), for: turn) }
                presenter.presentApprovals([approval], assistantID: assistantID)
            }
            switch await resolveOutOfProjectAccess(item) {
            case .allowed(let grantedRoots):
                if let error = WebToolProtocolEmulator.validate(
                    item.call, projectRoot: projectRoot, accessLevel: level, grantedRoots: grantedRoots) {
                    return .deny(reason: WebToolProtocolEmulator.validationResultText(for: error, callName: call.name))
                }
                state.repeatCache.allowExplicitRetry(call, ownerID: repeatOwnerID)
                state.approvedCalls.insert(DirectTurnEngineState.fingerprint(call))
                return .allow
            case .denied(let message):
                return .deny(reason: message)
            case .notApplicable:
                break
            }
        }
        if let validationError = item.validationError {
            return .deny(reason: WebToolProtocolEmulator.validationResultText(
                for: validationError, callName: call.name))
        }
        if let denial = item.denialReason { return .deny(reason: denial) }
        if let approval = item.approval {
            if let turn { phases.move(to: .awaitingApproval(tool: call.name), for: turn) }
            presenter.presentApprovals([approval], assistantID: assistantID)
            let approved = await presenter.awaitVerdict(approval, assistantID: assistantID)
            guard !Task.isCancelled, turn.map(phases.isActive) != false else { return .deny(reason: "cancelled") }
            guard approved else {
                return .deny(reason: "user denied permission: \(call.name) was not executed.")
            }
            state.repeatCache.allowExplicitRetry(call, ownerID: repeatOwnerID)
            let key = DirectTurnEngineState.fingerprint(call)
            state.approvedCalls.insert(key)
            if approval.isDestructive { state.destructiveApproved.insert(key) }
        }
        return .allow
    }

    /// - Input: вызов.
    /// - Output: результат инструмента.
    /// - What: вопросы обслуживает хост, повторный идентичный вызов берётся
    ///   из кэша, одобренный вызов идёт с `userApproved` (и красной
    ///   карточкой), остальные — через обычный гейт исполнителя.
    /// - Dependencies: `InteractiveQuestionRouter`, `ToolCallRepeatCache`,
    ///   `ProjectWebToolExecutor`.
    package func execute(_ call: WebToolCall) async -> String {
        await executeOutcome(call).text
    }

    /// - Input: no arguments; called after the host accepts newly completed background input.
    /// - Output: none.
    /// - What: a new host observation can change the missing-path state; retire only this owner's failure streak.
    /// - Dependencies: repeat cache.
    package func invalidateRepeatFailureStreak() {
        state.repeatCache.invalidate(ownerID: repeatOwnerID)
    }

    /// - Input: already-approved actual call.
    /// - Output: true only when the current normalized literal quote shape stays within
    ///   the actual executor root and existing worker worktree boundary.
    /// - What: eligibility for a deny-only observation, not a new path grant.
    /// - Dependencies: existing path resolver and worker boundary.
    private func localQuoteFailureEligible(_ call: WebToolCall) -> Bool {
        guard let path = ToolCallRepeatCache.quotedAbsoluteListPath(call),
              !executor.projectRoot.isEmpty,
              WebToolProtocolEmulator.isPathInsideRoot(path, root: executor.projectRoot) else { return false }
        let normalized = WebToolCall(name: WebEmulatedTool.listDir.rawValue,
            arguments: WebToolProtocolEmulator.normalizedArguments(for: .listDir, from: call.arguments))
        return executor.workerBoundaryDenial(tool: .listDir, call: normalized) == nil
    }

    /// - Input: actual call after the existing approval/provenance gate.
    /// - Output: tool text plus a host-only repeat-block receipt for two typed quote-shaped directory failures.
    /// - What: preserves successful-call replay and binds only typed quote-failure observations to the owner.
    /// - Dependencies: ToolCallRepeatCache, ProjectWebToolExecutor, TurnToolExecution.
    package func executeOutcome(_ call: WebToolCall,
                                capturePhysicalReadEvidence: Bool = false) async -> TurnToolExecution {
        guard !Task.isCancelled, turn.map(phases.isActive) != false else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        let presenter = presenter
        if let questionResult = await InteractiveQuestionRouter.routeIfQuestion(
            call: call, sessionID: sessionID ?? "", center: executor.services.questions,
            present: { pending in presenter.presentQuestion(pending) }) {
            state.repeatCache.invalidate(ownerID: repeatOwnerID)
            return TurnToolExecution(text: questionResult)
        }
        guard !Task.isCancelled, turn.map(phases.isActive) != false else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        guard state.repeatCache.validateReplayOwner(ownerID: repeatOwnerID, accessLevel: accessLevel()) else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        // Legacy successful replay does no physical work: it must not turn an
        // alternating A/cached-B/A failure loop into apparent fresh progress.
        if let cached = state.repeatCache.cachedResult(for: call) {
            return TurnToolExecution(text: cached + "\n[identical call already executed in this turn — cached result returned, tool not re-run]",
                                     cachedReplay: true)
        }
        let backgroundRevision: UUID?
        if localQuoteFailureEligible(call) {
            backgroundRevision = await executor.services.backgroundCommands.localReadFailureRevision()
        } else {
            backgroundRevision = nil
        }
        guard !Task.isCancelled, turn.map(phases.isActive) != false else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        // The actor await can also precede a concurrent cache publication.
        // Recheck the same owner/access before replay; never admit a cached
        // result into the physical failure-streak accounting.
        guard state.repeatCache.validateReplayOwner(ownerID: repeatOwnerID, accessLevel: accessLevel()) else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        if let cached = state.repeatCache.cachedResult(for: call) {
            return TurnToolExecution(text: cached + "\n[identical call already executed in this turn — cached result returned, tool not re-run]",
                                     cachedReplay: true)
        }
        // The await above may have outlived a symlink/worker boundary change.
        let eligible = backgroundRevision != nil && localQuoteFailureEligible(call)
        let ticket: ToolCallRepeatCache.ExecutionTicket?
        switch state.repeatCache.admit(call, ownerID: repeatOwnerID, accessLevel: accessLevel(),
                                      localFailureEligible: eligible, backgroundRevision: backgroundRevision) {
        case .repeatBlocked(let reason): return TurnToolExecution(text: reason, repeatBlocked: true)
        case .stale: return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        case .execute(let admitted): ticket = admitted
        }
        let key = DirectTurnEngineState.fingerprint(call)
        let approved = state.approvedCalls.contains(key)
        let destructive = state.destructiveApproved.contains(key)
        // Every actual dispatch has its own host-only observer. A tool result
        // (including untrusted text) cannot impersonate this observation.
        let observed = Mutex<ToolCallRepeatCache.ReadEvidence?>(nil)
        var scopedExecutor = executor
        let physical = Mutex<(success: [OrdinaryPhysicalLocalReadObservation],
                              failure: [OrdinaryPhysicalLocalReadFailureObservation])>(([], []))
        let physicalAccess = capturePhysicalReadEvidence ? accessLevel() : nil
        scopedExecutor.physicalLocalReadObservation = nil
        scopedExecutor.physicalLocalReadFailureObservation = nil
        if capturePhysicalReadEvidence {
            scopedExecutor.physicalLocalReadObservation = { observation in
                physical.withLock { $0.success.append(observation) }
            }
            scopedExecutor.physicalLocalReadFailureObservation = { observation in
                physical.withLock { $0.failure.append(observation) }
            }
        }
        if ticket != nil {
            scopedExecutor.repeatReadEvidence = { evidence in
                observed.withLock { $0 = evidence }
            }
        }
        let result: String
        if approved {
            result = await scopedExecutor.execute(call, userApproved: true, destructiveCardApproved: destructive)
        } else {
            let outcome = await scopedExecutor.executeAutomatically(call, liveAccessLevel: {
                guard !Task.isCancelled, self.turn.map(self.phases.isActive) != false else { return nil }
                return self.accessLevel()
            })
            switch outcome {
            case .admissionRefused(let refusal):
                state.repeatCache.complete(ticket, evidence: nil, accessLevel: accessLevel(), backgroundRevision: nil)
                return TurnToolExecution(text: refusal, disposition: .denied)
            case .cancelled(let refusal):
                state.repeatCache.complete(ticket, evidence: nil, accessLevel: accessLevel(), backgroundRevision: nil)
                return TurnToolExecution(text: refusal, disposition: .cancelled)
            case .result(let output): result = output
            }
        }
        let completionBackground: UUID?
        if ticket != nil {
            completionBackground = await executor.services.backgroundCommands.localReadFailureRevision()
        } else {
            completionBackground = nil
        }
        let active = !Task.isCancelled && turn.map(phases.isActive) != false
        let evidence = active ? observed.withLock { $0 } : nil
        state.repeatCache.complete(ticket, evidence: evidence, accessLevel: accessLevel(),
                                   backgroundRevision: completionBackground)
        if active { state.repeatCache.record(call: call, result: result) }
        // Physical failures already carry the established quote feedback from
        // list_dir. Typed evidence controls only the no-dispatch repeat block.
        // A retired or access-changed owner cannot upgrade a returned
        // result into persisted physical evidence. The wire outcome remains.
        let localRead: (success: OrdinaryPhysicalLocalReadObservation?,
                        failure: OrdinaryPhysicalLocalReadFailureObservation?)
        if active && physicalAccess == accessLevel() {
            localRead = physical.withLock { facts in
                // One actual dispatch has at most one typed physical fact.
                // Reject multiplicity or conflicting outcome observations.
                guard facts.success.count + facts.failure.count == 1 else { return (nil, nil) }
                return (facts.success.first, facts.failure.first)
            }
        } else { localRead = (nil, nil) }
        return TurnToolExecution(text: result, physicalReadObservation: localRead.success,
                                 physicalReadFailureObservation: localRead.failure)
    }

    /// Доступ к папке вне проекта решает пользователь: одобрение пускает
    /// вызов, отказ уходит модели (она перестаёт повторять и спрашивает).
    ///
    /// - Input: подготовленный вызов.
    /// - Output: итог запроса доступа.
    /// - What: ждёт вердикт по карточке доступа.
    /// - Dependencies: `TurnApprovalPresenter`, `OutOfProjectAccessLogic`.
    package func resolveOutOfProjectAccess(_ item: PreparedLocalToolCall) async -> OutOfProjectAccessOutcome {
        guard case .pathEscapesProject(let path)? = item.validationError,
              let approval = item.approval else { return .notApplicable }
        let approved = await presenter.awaitVerdict(approval, assistantID: assistantID)
        guard !Task.isCancelled else { return .notApplicable }
        guard approved else {
            return .denied(message: OutOfProjectAccessLogic.denialMessage(tool: item.call.name, path: path))
        }
        return .allowed(grantedRoots: [approval.accessGrant].compactMap { $0 })
    }
}
