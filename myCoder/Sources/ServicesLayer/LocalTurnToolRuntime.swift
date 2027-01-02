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

    package private(set) var executor: ProjectWebToolExecutor
    package let state: DirectTurnEngineState
    private let presenter: any TurnApprovalPresenter
    /// One dispatch only. Never a user grant or permission to bypass the repeat guard.
    private var delegated: [String: OrchestratorToolRisk] = [:]
    private let assistantID: String
    private let sessionID: String?
    private var projectRoot: String
    private let agentMode: AgentMode
    /// Уровень доступа читается в момент решения: пользователь может
    /// поменять его посреди хода.
    private let accessLevel: () -> AccessLevel
    /// Центр фаз приложения: индикатор «ждёт подтверждения».
    private let phases: TurnPhaseCenter
    private let turn: TurnPhaseCenter.Turn?
    private let repeatOwnerID = UUID()
    private let advertisedTools: CapturedTurnToolAdmission?
    private let capturedScopeCurrent: @MainActor () -> Bool
    private let localEditCurrent: (@MainActor () -> Bool)?
    private let legacyDelegationTools: CapturedTurnToolAdmission?
    private let physicalOwnerCurrent: (@MainActor @Sendable () -> Bool)?
    private let legacyProjectlessOwner: LegacyServeStoredDispatchOwner?
    /// - Input: исполнитель проекта, состояние хода, показ решений, id
    ///   сообщения и сессии, корень проекта, режим, текущий уровень доступа
    ///   и центр фаз приложения; capturedScopeCurrent — проверка точного сохранённого владельца.
    /// - Output: среда инструментов хода.
    /// - What: связывает решение и исполнение одного хода.
    /// - Dependencies: нет.
    package init(executor: ProjectWebToolExecutor, state: DirectTurnEngineState,
                 presenter: any TurnApprovalPresenter, assistantID: String, sessionID: String?,
                 projectRoot: String, agentMode: AgentMode, accessLevel: @escaping () -> AccessLevel,
                 phases: TurnPhaseCenter, turn: TurnPhaseCenter.Turn? = nil,
                 advertisedTools: CapturedTurnToolAdmission? = nil,
                 capturedScopeCurrent: @escaping @MainActor () -> Bool = { true },
                 legacyDelegationTools: CapturedTurnToolAdmission? = nil,
                 localEditCurrent: (@MainActor () -> Bool)? = nil,
                 physicalOwnerCurrent: (@MainActor @Sendable () -> Bool)? = nil,
                 legacyProjectlessOwner: LegacyServeStoredDispatchOwner? = nil) {
        self.localEditCurrent = localEditCurrent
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
        self.advertisedTools = advertisedTools
        self.capturedScopeCurrent = capturedScopeCurrent
        self.legacyDelegationTools = legacyDelegationTools
        self.physicalOwnerCurrent = physicalOwnerCurrent
        self.legacyProjectlessOwner = executor.isProjectless ? legacyProjectlessOwner : nil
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
            scopedSource: { call in await self.externalSourceInCurrentScope(call) },
            executeOutcome: { call in await self.executeOutcome(call, capturePhysicalReadEvidence: capturePhysicalReadEvidence) }),
         ChatTurnApprovalGate(scopedApproval: { call, afterExternalRead, pendingExternalReadInBatch in
             await self.approve(call, afterExternalRead: afterExternalRead,
                                pendingExternalReadInBatch: pendingExternalReadInBatch)
         }))
    }

    /// - Input: this exact legacy runtime and its owner-bound promotion, if any.
    /// - Output: true with the same original executor or its one committed root projection.
    /// - What: clear old root-specific approvals, delegation and cache; no new undo/search permission.
    /// - Dependencies: captured transition, physical owner and existing executor copy.
    private func refreshLegacyProjection() -> Bool {
        LegacyPromotedToolProjection.refresh(owner: legacyProjectlessOwner, physicalOwnerCurrent: physicalOwnerCurrent,
            sessionID: sessionID, executor: &executor, projectRoot: &projectRoot, delegated: &delegated,
            state: state, repeatOwnerID: repeatOwnerID)
    }

    /// - Input: proposed call for engine external-source classification.
    /// - Output: current root-bound source, or nil for a retired owner.
    /// - What: never classify against the old fallback root after a committed promotion.
    /// - Dependencies: refreshLegacyProjection, actual executor.
    private func externalSourceInCurrentScope(_ call: WebToolCall) async -> String? {
        guard refreshLegacyProjection() else { return nil }
        return await executor.externalSource(of: call)
    }
    /// - Input: this runtime's exact existing owner and captured attempt.
    /// - Output: true only while the original attempt and executor scope still agree.
    /// - What: no visible-chat substitution or unbound captured approval.
    /// - Dependencies: TurnPhaseCenter, immutable executor IDs and exact saved storage scope.
    private var capturedOwnerCurrent: Bool {
        physicalOwnerCurrent?() != false && (advertisedTools == nil || scopedToolOwnerCurrent)
    }

    private var scopedToolOwnerCurrent: Bool {
        guard let turn, phases.isActive(turn),
              turn.assistantID?.utf8.elementsEqual(assistantID.utf8) == true,
              executor.messageId?.utf8.elementsEqual(assistantID.utf8) == true,
              turn.sessionID.map({ Data($0.utf8) }) == sessionID.map({ Data($0.utf8) }),
              executor.sessionId.map({ Data($0.utf8) }) == sessionID.map({ Data($0.utf8) }),
              executor.projectRoot.utf8.elementsEqual(projectRoot.utf8),
              executor.planWorkspaceRedirect == (agentMode == .plan) else { return false }
        return capturedScopeCurrent()
    }

    /// - Input: the original accepted approval presenter and real active turn.
    /// - Output: a live deny-only check before physical delegated admission.
    /// - What: Stop, retired owner, changed access or mode cannot borrow a decision.
    /// - Dependencies: capturedOwnerCurrent, TurnApprovalPresenter.
    private var delegatedAuthorityCurrent: Bool {
        !Task.isCancelled && turn.map(phases.isActive) != false && capturedOwnerCurrent
            && (legacyDelegationTools == nil || scopedToolOwnerCurrent)
            && (presenter.delegatesToolDecisions || localEditCurrent?() == true)
            && accessLevel() == .askBeforeChanges
    }

    /// Legacy Serve keeps its manual behavior for calls outside the original
    /// advertised built-in boundary. A delegated effect must be a member at
    /// decision time and immediately before physical execution, never MCP.
    /// - Input: The exact proposed local tool call.
    /// - Output: True for unrestricted legacy behavior or a captured built-in membership.
    /// - What: Keep delegated approvals within the original tool contract before decision and dispatch.
    /// - Dependencies: CapturedToolExecutionFence, the captured mode and executor MCP runtime.
    private func permitsLegacyDelegation(_ call: WebToolCall) -> Bool {
        guard let legacyDelegationTools else { return true }
        if case .builtIn = CapturedToolExecutionFence.resolve(call, boundary: legacyDelegationTools,
            mode: agentMode, runtime: executor.mcpRuntime) { return true }
        return false
    }

    /// - Input: actual proposed call and captured contract of this runtime.
    /// - Output: refusal before approval, question, cache or dispatch.
    /// - What: eligibility alone never grants a tool or overrides existing mode/approval policy.
    /// - Dependencies: CapturedToolExecutionFence.resolve.
    private func capturedToolRefusal(_ call: WebToolCall) -> String? {
        guard let advertisedTools else { return nil }
        return CapturedToolExecutionFence.resolve(call, boundary: advertisedTools,
            mode: agentMode, runtime: executor.mcpRuntime).refusalText
    }

    /// - Input: the actual proposed tool call.
    /// - Output: true when the current output can be reassessed rather than treated as new authority.
    /// - What: classify reviewed commands or the exact permitted project-edit review route; grant no approval.
    /// - Dependencies: untrustedSources, OrchestratorToolRisk.
    private func hasReassessableOutput(_ call: WebToolCall) -> Bool {
        // A reviewed command may return untrusted data. Reassess subsequent
        // actions against the user request alone, never the terminal transcript.
        executor.untrustedSources.hasOnlyReviewedCommands
            || (agentMode == .build && executor.untrustedSources.hasExternalRead
                && OrchestratorToolRisk.route(call, executor: executor) == .assess
                && OrchestratorToolRisk.route(call, root: projectRoot, reviewedOutput: false) == .projectEdit)
    }

    /// - Input: вызов и признак «ход уже читал внешний источник» (п. 8.2).
    /// - Output: вердикт «разрешить/отказать с причиной».
    /// - What: plan-режим, проверка аргументов, граница проекта (карточка
    ///   доступа), карточка одобрения; одобренные вызовы запоминаются для
    ///   исполнения.
    /// - Dependencies: `LocalToolCallPreparation`, `TurnApprovalPresenter`,
    ///   `TurnPhaseCenter`.
    package func approve(_ call: WebToolCall, afterExternalRead: Bool,
                         pendingExternalReadInBatch: Bool = false) async -> TurnApprovalVerdict {
        guard refreshLegacyProjection() else { return .deny(reason: "cancelled") }
        let scope = LegacyPromotedToolProjection(executor: executor, owner: legacyProjectlessOwner)
        let verdict = await approveInCurrentScope(call, afterExternalRead: afterExternalRead,
            pendingExternalReadInBatch: pendingExternalReadInBatch)
        guard scope.current() else {
            let key = DirectTurnEngineState.fingerprint(call)
            delegated.removeValue(forKey: key)
            state.approvedCalls.remove(key)
            state.destructiveApproved.remove(key)
            return .deny(reason: "cancelled: the captured project changed")
        }
        return verdict
    }
    /// - Input: a call with its current captured executor and approval policy.
    /// - Output: the original access verdict before any root-transition recheck.
    /// - What: preserve existing manual/automatic permission behavior.
    /// - Dependencies: local tool preparation and presenter.
    private func approveInCurrentScope(_ call: WebToolCall, afterExternalRead: Bool,
        pendingExternalReadInBatch: Bool) async -> TurnApprovalVerdict {
        guard !Task.isCancelled, turn.map(phases.isActive) != false, capturedOwnerCurrent else {
            return .deny(reason: "cancelled")
        }
        if let refusal = capturedToolRefusal(call) { return .deny(reason: refusal) }
        let level = accessLevel()
        let internalReview = presenter.delegatesToolDecisions && level == .askBeforeChanges
        let reviewedOutput = internalReview && !pendingExternalReadInBatch && hasReassessableOutput(call)
        let prepared = LocalToolCallPreparation.prepare(
            [call], modelContext: state.finalText, projectRoot: projectRoot,
            projectSearchScope: executor.effectiveProjectSearchScope,
            accessLevel: level, agentMode: agentMode, afterExternalRead: afterExternalRead && !reviewedOutput,
            mcp: executor.mcpRuntime)
        guard let item = prepared.first else {
            return .deny(reason: "error: the call was not prepared")
        }
        guard capturedOwnerCurrent, !Task.isCancelled else { return .deny(reason: "cancelled") }
        if let refusal = capturedToolRefusal(call) { return .deny(reason: refusal) }
        if case .pathEscapesProject = item.validationError,
           let verdict = await approveOutOfProject(item, call: call, level: level) {
            return verdict
        }
        if let validationError = item.validationError {
            return .deny(reason: WebToolProtocolEmulator.validationResultText(
                for: validationError, callName: call.name))
        }
        if let denial = item.denialReason { return .deny(reason: denial) }
        if let approval = item.approval {
            // Delegate only the folder handoff. The selected destination must
            // pass the normal edit checks before exclusive first-file creation.
            if internalReview, agentMode == .build, executor.isProjectless,
               executor.projectlessWritePrompt != nil, executor.projectlessWriteSelectionCurrent != nil,
               !executor.planWorkspaceRedirect, !afterExternalRead, !pendingExternalReadInBatch,
               !OrchestratorAutoAnswerLogic.isCriticalApproval(approval),
               delegatedAuthorityCurrent, permitsLegacyDelegation(call),
               ToolCallRepeatCache.canonicalTool(call) == .writeFile {
                delegated[DirectTurnEngineState.fingerprint(call)] = .projectEdit
                return .allow
            }
            if !internalReview, localEditCurrent != nil, legacyDelegationTools != nil,
               agentMode == .build, !afterExternalRead, !pendingExternalReadInBatch,
               !OrchestratorAutoAnswerLogic.isCriticalApproval(approval),
               delegatedAuthorityCurrent, permitsLegacyDelegation(call),
               OrchestratorToolRisk.route(call, executor: executor) == .projectEdit {
                delegated[DirectTurnEngineState.fingerprint(call)] = .projectEdit
                return .allow
            }
            if internalReview, !OrchestratorAutoAnswerLogic.isCriticalApproval(approval),
               let verdict = await delegateIfEligible(call, approval: approval) { return verdict }
            if let turn { phases.move(to: .awaitingApproval(tool: call.name), for: turn) }
            presenter.presentApprovals([approval], assistantID: assistantID)
            let approved = await presenter.awaitVerdict(approval, assistantID: assistantID)
            guard !Task.isCancelled, turn.map(phases.isActive) != false, capturedOwnerCurrent else {
                return .deny(reason: "cancelled")
            }
            if let refusal = capturedToolRefusal(call) { return .deny(reason: refusal) }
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

    /// - Input: validated operation in orchestrator mode, with no mandatory user verdict.
    /// - Output: one exact automatic decision, or nil for a real user card.
    /// - What: handle routine edits locally. Assess other effects in the captured
    ///   session before entering the waiting-for-user phase.
    /// - Dependencies: OrchestratorToolRisk, TurnApprovalPresenter, captured boundary.
    private func delegateIfEligible(_ call: WebToolCall, approval: PendingToolApproval) async -> TurnApprovalVerdict? {
        guard delegatedAuthorityCurrent, permitsLegacyDelegation(call) else { return nil }
        let route = OrchestratorToolRisk.route(call, executor: executor)
        switch route {
        case .manual: return nil
        case .projectEdit: break
        case .assess:
            // Omit model-written rationale (it may quote an external source).
            guard let payload = OrchestratorToolRisk.assessmentPayload(call, root: projectRoot) else { return nil }
            let proposal = PendingToolApproval(callID: approval.callID, tool: approval.tool, message: payload)
            let decision = await presenter.assessTool(proposal)
            guard delegatedAuthorityCurrent, permitsLegacyDelegation(call) else {
                return .deny(reason: "cancelled")
            }
            if let refusal = capturedToolRefusal(call) { return .deny(reason: refusal) }
            guard decision == true else {
                return .deny(reason: decision == nil
                    ? "Orchestrator assessment unavailable. Tool not run. Use a narrower, verifiable project operation."
                    : "Orchestrator declined this operation as outside the safe scope of the task. Tool not run.")
            }
        }
        delegated[DirectTurnEngineState.fingerprint(call)] = route
        return .allow
    }

    /// - Input: prepared exact out-of-project call, original model call and access snapshot.
    /// - Output: approved/denied verdict; nil keeps the original validation refusal.
    /// - What: isolate the existing path-specific card, awaited answer and exact grant recheck.
    /// - Dependencies: resolveOutOfProjectAccess, validation, captured tool membership and repeat cache.
    private func approveOutOfProject(_ item: PreparedLocalToolCall, call: WebToolCall,
                                     level: AccessLevel) async -> TurnApprovalVerdict? {
        // Карточка доступа регистрируется ДО ожидания вердикта: иначе
        // ожидание ждёт карточку, которую никто не показал (F10).
        if let approval = item.approval {
            if let turn { phases.move(to: .awaitingApproval(tool: call.name), for: turn) }
            presenter.presentApprovals([approval], assistantID: assistantID)
        }
        switch await resolveOutOfProjectAccess(item) {
        case .allowed(let grantedRoots):
            guard !Task.isCancelled, turn.map(phases.isActive) != false, capturedOwnerCurrent else {
                return .deny(reason: "cancelled")
            }
            if let refusal = capturedToolRefusal(call) { return .deny(reason: refusal) }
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
            return nil
        }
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
        guard refreshLegacyProjection() else {
            return .init(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        let projection = LegacyPromotedToolProjection(executor: executor, owner: legacyProjectlessOwner)
        let ownFirstWrite = projection.wasStandalone && WebToolProtocolEmulator.canonicalized(call).name == "write_file"
        guard !Task.isCancelled, turn.map(phases.isActive) != false else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        if !capturedOwnerCurrent || !projection.current() {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        if let refusal = capturedToolRefusal(call) {
            return TurnToolExecution(text: refusal, disposition: .denied)
        }
        let key = DirectTurnEngineState.fingerprint(call)
        let decision = delegated.removeValue(forKey: key)
        if decision != nil && (!delegatedAuthorityCurrent || !permitsLegacyDelegation(call)) {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        let presenter = presenter
        if advertisedTools != nil || physicalOwnerCurrent != nil {
            if let outcome = await InteractiveQuestionRouter.routeCapturedQuestion(
                call: call, sessionID: sessionID ?? "", center: executor.services.questions,
                isCurrent: { projection.current() && self.capturedOwnerCurrent && self.capturedToolRefusal(call) == nil },
                present: { presenter.presentCapturedQuestion($0) },
                dismiss: { presenter.dismissCapturedQuestion(requestID: $0) }) {
                if outcome.disposition == .observed { state.repeatCache.invalidate(ownerID: repeatOwnerID) }
                return outcome
            }
        } else if let questionResult = await InteractiveQuestionRouter.routeIfQuestion(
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
        if !capturedOwnerCurrent || !projection.current() {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        if let refusal = capturedToolRefusal(call) {
            return TurnToolExecution(text: refusal, disposition: .denied)
        }
        // Legacy successful replay does no physical work: it must not turn an
        // alternating A/cached-B/A failure loop into apparent fresh progress.
        if ToolCallRepeatCache.canonicalTool(call) != .writeFile, let cached = state.repeatCache.cachedResult(for: call) {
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
        if !capturedOwnerCurrent || !projection.current() {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        if let refusal = capturedToolRefusal(call) {
            return TurnToolExecution(text: refusal, disposition: .denied)
        }
        guard state.repeatCache.validateReplayOwner(ownerID: repeatOwnerID, accessLevel: accessLevel()) else {
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        if ToolCallRepeatCache.canonicalTool(call) != .writeFile, let cached = state.repeatCache.cachedResult(for: call) {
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
        let approved = decision == nil && state.approvedCalls.contains(key)
        let destructive = state.destructiveApproved.contains(key)
        // Every actual dispatch has its own host-only observer. A tool result
        // (including untrusted text) cannot impersonate this observation.
        let observed = Mutex<ToolCallRepeatCache.ReadEvidence?>(nil)
        var scopedExecutor = executor
        let boundary = advertisedTools ?? (decision == nil ? nil : legacyDelegationTools)
        let executionFence: CapturedToolExecutionFence?
        if boundary != nil || physicalOwnerCurrent != nil {
            executionFence = CapturedToolExecutionFence(boundary: boundary, mode: agentMode,
                isCurrent: {
                    projection.current(allowOwnPromotion: ownFirstWrite)
                        && (decision == nil ? self.capturedOwnerCurrent : self.delegatedAuthorityCurrent)
                })
        } else { executionFence = nil }
        scopedExecutor.capturedExecutionFence = executionFence
        if decision != nil {
            scopedExecutor.delegatedCurrent = { projection.current() && self.delegatedAuthorityCurrent }
        }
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
            let outcome = await scopedExecutor.executeAutomatically(call, decision: decision, liveAccessLevel: {
                guard decision == nil || (self.delegatedAuthorityCurrent && self.permitsLegacyDelegation(call)) else { return nil }
                guard !Task.isCancelled, self.turn.map(self.phases.isActive) != false,
                      projection.current(allowOwnPromotion: ownFirstWrite), self.capturedOwnerCurrent else { return nil }
                if let denial = self.capturedToolRefusal(call) {
                    _ = executionFence?.refuse(.denied(denial))
                    return nil
                }
                return self.accessLevel()
            })
            switch outcome {
            case .admissionRefused(let refusal):
                state.repeatCache.complete(ticket, evidence: nil, accessLevel: accessLevel(), backgroundRevision: nil)
                return TurnToolExecution(text: refusal, disposition: .denied)
            case .cancelled(let refusal):
                state.repeatCache.complete(ticket, evidence: nil, accessLevel: accessLevel(), backgroundRevision: nil)
                if !Task.isCancelled, turn.map(phases.isActive) != false, capturedOwnerCurrent,
                   case .denied(let denied)? = executionFence?.failure {
                    return TurnToolExecution(text: denied, disposition: .denied)
                }
                return TurnToolExecution(text: refusal, disposition: .cancelled)
            case .result(let output): result = output
            }
        }
        if let failure = executionFence?.failure {
            state.repeatCache.complete(ticket, evidence: nil, accessLevel: accessLevel(), backgroundRevision: nil)
            if !Task.isCancelled, turn.map(phases.isActive) != false, capturedOwnerCurrent,
               case .denied(let reason) = failure {
                return TurnToolExecution(text: reason, disposition: .denied)
            }
            return TurnToolExecution(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled)
        }
        let completionBackground: UUID?
        if ticket != nil {
            completionBackground = await executor.services.backgroundCommands.localReadFailureRevision()
        } else {
            completionBackground = nil
        }
        // The authorized operation may already have run. Recheck the exact
        // captured owner after all dispatch awaits before exposing output or
        // physical evidence, and never call this a pre-dispatch refusal.
        if !projection.current(allowOwnPromotion: ownFirstWrite)
            || ((advertisedTools != nil || physicalOwnerCurrent != nil) && !capturedOwnerCurrent)
            || (decision != nil && !delegatedAuthorityCurrent) {
            state.repeatCache.complete(ticket, evidence: nil, accessLevel: accessLevel(), backgroundRevision: nil)
            return TurnToolExecution(text: "Tool outcome withheld because the captured request is no longer current; the operation may already have completed.",
                                     disposition: .cancelled)
        }
        if ownFirstWrite, projection.didPromote {
            // Return the actual exclusive write result, never cache an old-root tool outcome.
            guard refreshLegacyProjection() else { return .init(text: ToolCallSkipReason.cancelled.text, disposition: .cancelled) }
            return .init(text: result)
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
