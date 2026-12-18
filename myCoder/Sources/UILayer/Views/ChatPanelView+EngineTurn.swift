import Foundation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: вызов, исполнитель, id сообщения, корень проекта, режим,
    ///   контекст модели и состояние хода.
    /// - Output: вердикт «разрешить/отказать с причиной».
    /// - What: та же логика, что была в цикле DirectOpenAI: plan-режим,
    ///   валидация, граница проекта (карточка доступа), карточка одобрения.
    ///   Одобренные вызовы запоминаются для исполнителя.
    /// - Dependencies: `prepareLocalToolCalls`, `resolveOutOfProjectAccess`,
    ///   `enqueueLocalToolApprovals`, `awaitLocalToolApproval`.
    @MainActor
    package func engineApproval(for call: WebToolCall,
                                executor: ProjectWebToolExecutor,
                                assistantID: String,
                                projectRoot: String,
                                agentMode: AgentMode,
                                modelContext: String,
                                afterExternalRead: Bool = false,
                                state: DirectTurnEngineState) async -> TurnApprovalVerdict {
        let prepared = prepareLocalToolCalls(
            [call], modelContext: modelContext, projectRoot: projectRoot,
            accessLevel: appState.effectiveAccessLevel, agentMode: agentMode,
            afterExternalRead: afterExternalRead)
        guard let item = prepared.first else {
            return .deny(reason: "error: the call was not prepared")
        }
        if case .pathEscapesProject = item.validationError {
            // Карточка доступа регистрируется ДО ожидания вердикта: иначе
            // awaitVerdict ждёт approval, которого никто не показал (F10).
            if let approval = item.approval {
                enqueueLocalToolApprovals([approval], assistantID: assistantID)
            }
            switch await resolveOutOfProjectAccess(item, assistantID: assistantID) {
            case .allowed(let grantedRoots):
                if let error = WebToolProtocolEmulator.validate(
                    item.call, projectRoot: projectRoot,
                    accessLevel: appState.effectiveAccessLevel,
                    grantedRoots: grantedRoots) {
                    return .deny(reason: WebToolProtocolEmulator.validationResultText(
                        for: error, callName: call.name))
                }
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
            _ = state.phase.move(to: .awaitingApproval(tool: call.name))
            TurnPhaseCenter.shared.set(
                state.phase.phase,
                sessionID: messageStore.sessionID(owningMessageID: assistantID))
            enqueueLocalToolApprovals([approval], assistantID: assistantID)
            let approved = await awaitLocalToolApproval(approval, assistantID: assistantID)
            guard !Task.isCancelled else { return .deny(reason: "cancelled") }
            guard approved else {
                return .deny(reason: "user denied permission: \(call.name) was not executed.")
            }
            let key = DirectTurnEngineState.fingerprint(call)
            state.approvedCalls.insert(key)
            if approval.isDestructive { state.destructiveApproved.insert(key) }
        }
        return .allow
    }

    /// - Input: вызов, исполнитель, id сессии и состояние хода.
    /// - Output: результат инструмента.
    /// - What: вопросы обслуживает хост, повторный идентичный вызов берётся из
    ///   кэша, одобренный вызов идёт с `userApproved` (и красной карточкой),
    ///   остальные — через обычный гейт исполнителя.
    /// - Dependencies: `InteractiveQuestionRouter`, `ToolCallRepeatCache`,
    ///   `ProjectWebToolExecutor`.
    @MainActor
    package func engineExecute(_ call: WebToolCall,
                               executor: ProjectWebToolExecutor,
                               sessionID: String?,
                               state: DirectTurnEngineState) async -> String {
        if let questionResult = await InteractiveQuestionRouter.routeIfQuestion(
            call: call,
            sessionID: sessionID ?? "",
            present: { pending in self.presentLocalQuestion(pending) }) {
            return questionResult
        }
        if let cached = state.repeatCache.cachedResult(for: call) {
            return cached + "\n[identical call already executed in this turn — cached result returned, tool not re-run]"
        }
        let key = DirectTurnEngineState.fingerprint(call)
        let approved = state.approvedCalls.contains(key)
        let destructive = state.destructiveApproved.contains(key)
        let result = approved
            ? await executor.execute(call, userApproved: true, destructiveCardApproved: destructive)
            : await executor.execute(call)
        state.repeatCache.record(call: call, result: result)
        return result
    }

    /// - Input: состояние хода.
    /// - Output: накопленный reasoning или nil.
    /// - What: склеивает порции reasoning для живого показа.
    /// - Dependencies: `DirectTurnEngineState.reasoningChunks`.
    private func reasoningText(_ state: DirectTurnEngineState) -> String? {
        state.reasoningChunks.isEmpty ? nil : state.reasoningChunks.joined()
    }

    /// - Input: событие движка, id сообщения/сессии, корень проекта, флаг
    ///   projectless и состояние хода.
    /// - Output: нет.
    /// - What: обновляет сообщение, таймлайн и панель плана по событиям хода.
    /// - Dependencies: `AssistantTurnPartsLogic`, `localToolParts`,
    ///   `publishTimeline`, `TodoPanelSyncLogic`, `ProjectTodoStore`.
    @MainActor
    package func reduceEngineEvent(_ event: TurnEvent,
                                   assistantID: String,
                                   sessionID: String?,
                                   projectRoot: String,
                                   isProjectless: Bool,
                                   state: DirectTurnEngineState) {
        // Единственное место, где событие превращается в переход состояния.
        DirectTurnPhaseLogic.apply(&state.phase, event: event)
        // Индикатор/консоль/статус читают одно состояние.
        TurnPhaseCenter.shared.set(state.phase.phase, sessionID: sessionID)
        switch event {
        case .text(let text):
            state.finalText = text
            if let sessionID {
                GenerationLogStore.shared.setStatus(sessionID: sessionID, nil)
            }
            ProviderHealthStore.shared.record(.ok, providerID: appState.selectedProviderID)
            // Живая карточка вызова, пока блок ещё печатается (п. 7.1).
            let now = Date()
            if state.cardStartedAt == nil { state.cardStartedAt = now }
            let liveCard = StreamingToolCallCardLogic.card(
                from: text, startedAt: state.cardStartedAt, now: now)
            if liveCard == nil { state.cardStartedAt = nil }
            messageStore.update(id: assistantID) { msg in
                if !text.isEmpty { msg.content = text }
                var parts = AssistantTurnPartsLogic.directStreamingParts(
                    timeline: state.timelineParts,
                    reasoning: reasoningText(state),
                    answer: text)
                if let liveCard { parts.append(.orchestratorNote(liveCard.headline)) }
                msg.parts = mergedDisplayParts(existing: msg.parts, into: parts)
                msg.setStreaming(true)
            }
            if let liveCard {
                let kilobytes = liveCard.bytes / 4096
                if kilobytes > state.lastCardLoggedKB {
                    state.lastCardLoggedKB = kilobytes
                    if let sessionID {
                        GenerationLogStore.shared.log(
                            sessionID: sessionID, "streaming \(liveCard.toolName): \(liveCard.sizeText)")
                    }
                }
            }
        case .reasoning(let chunk):
            state.reasoningChunks.append(chunk)
            if state.reasoningStartedAt == nil { state.reasoningStartedAt = Date() }
        case .toolStarted(let tool, let arguments, let callID):
            // Проза прошлой итерации перед вызовом сохраняется в таймлайне
            // (иначе оставался только последний текст ответа).
            let prose = ToolProtocolStripping.visibleText(from: state.finalText)
            if !prose.isEmpty, !state.timelineParts.contains(where: {
                if case .text(let existing) = $0 { return existing == prose }
                return false
            }) {
                state.timelineParts.append(.text(prose))
            }
            state.startedCalls[callID] = tool
            let args = arguments.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            state.timelineParts.append(.toolCall(name: tool, args: args, result: nil, callID: callID))
            // Живая карточка вызова видна до результата, а не после.
            publishTimeline(state.timelineParts, assistantID: assistantID)
        case .toolFinished(let tool, let callID, let result):
            state.finishedCalls.insert(callID)
            // Отклонённый/невалидный вызов тоже обязан попасть под спойлер
            // с причиной, а не исчезнуть.
            if !state.timelineParts.contains(where: {
                if case .toolCall(_, _, _, let id) = $0 { return id == callID }
                return false
            }) {
                state.timelineParts.append(.toolCall(name: tool, args: "", result: nil, callID: callID))
            }
            state.timelineParts = localToolParts(state.timelineParts, settingResult: result, callID: callID)
            publishTimeline(state.timelineParts, assistantID: assistantID)
            if TodoPanelSyncLogic.updatesChecklist(toolName: tool) {
                // Читаем чеклист напрямую из хранилища: замыкание событий
                // @Sendable и не может держать не-Sendable исполнитель.
                let todoItems = ProjectTodoStore.loadItems(
                    projectPath: projectRoot, sessionID: sessionID,
                    isProjectless: isProjectless)
                let steps = TodoPanelSyncLogic.steps(fromTodoItems: todoItems)
                appState.setSteps(steps, for: sessionID)
                if !steps.isEmpty { appState.showGoal = true }
                GoalPlanSyncService.sync(
                    todoItems: todoItems,
                    context: appState.goalContext(for: sessionID ?? ""))
            }
        case .usage(let usage):
            state.finalUsage = usage
        case .notice(let text):
            // Служебная строка (повтор, смена модели, обрыв) — в консоли,
            // статусе рядом с «Генерация…» и ОДНОЙ заметкой в таймлайне:
            // повторный текст заменяет прошлую, а не плодит части.
            if let sessionID {
                GenerationLogStore.shared.log(sessionID: sessionID, text)
                GenerationLogStore.shared.setStatus(sessionID: sessionID, text)
            }
            guard state.lastNotice != text else { break }
            state.lastNotice = text
            let note = "ℹ️ \(text)"
            if let index = state.timelineParts.lastIndex(where: { part in
                if case .orchestratorNote(let existing) = part { return existing.hasPrefix("ℹ️") }
                return false
            }) {
                state.timelineParts[index] = .orchestratorNote(note)
            } else {
                state.timelineParts.append(.orchestratorNote(note))
            }
        case .console(let line):
            // Диагностика стрима: только консоль, без заметки в сообщении.
            if let sessionID { GenerationLogStore.shared.log(sessionID: sessionID, line) }
        case .rawEvents(let events):
            state.allRawEvents.append(contentsOf: events)
        case .outputLimitWarning:
            outputLimitWarningMessage = OutputLimitWarningLogic.cardMessage(
                limit: state.finalUsage?.completionTokens)
        case .finished(let reason):
            // Лимит шагов: начатые вызовы не исполнились — честно помечаем.
            if reason == "iteration limit" {
                let notice = DirectTurnLoopLogic.limitNotice()
                for callID in state.startedCalls.keys where !state.finishedCalls.contains(callID) {
                    state.timelineParts = localToolParts(
                        state.timelineParts, settingResult: notice, callID: callID)
                }
                publishTimeline(state.timelineParts, assistantID: assistantID)
            }
        case .externalSourceRead:
            break
        }
    }
}
