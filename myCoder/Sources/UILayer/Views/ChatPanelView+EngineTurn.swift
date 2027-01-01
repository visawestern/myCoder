import Foundation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Показ решений хода в чате (книга, п. 3.1): карточки одобрения, ожидание
/// вердикта и вопросы модели. Исполнение инструментов — в `LocalTurnToolRuntime`.
@MainActor
package struct ChatApprovalPresenter: TurnApprovalPresenter {
    let view: ChatPanelView
    let turn: TurnPhaseCenter.Turn

    private let delegation: (any OrchestratorApprovalDelegation)?

    /// - Input: exact turn and optional verified, original Orchestrator authority.
    /// - Output: presenter whose ordinary/legacy default is always manual.
    /// - What: never infer delegation from the currently selected visible chat.
    /// - Dependencies: captured original human and turn.
    init(view: ChatPanelView, turn: TurnPhaseCenter.Turn, delegation: (any OrchestratorApprovalDelegation)? = nil) {
        self.view = view
        self.turn = turn
        self.delegation = delegation
    }

    package var delegatesToolDecisions: Bool { delegation?.current() == true }

    /// - Input: noncritical proposed operation.
    /// - Output: verdict only for its exact original owner.
    /// - What: original immutable user request and owned model route only.
    /// - Dependencies: CapturedOrchestratorToolAuthority.
    package func assessTool(_ approval: PendingToolApproval) async -> Bool? {
        await delegation?.assess(approval)
    }

    /// - Input: карточки и id сообщения.
    /// - Output: нет.
    /// - What: регистрирует карточки, уведомление и звук.
    /// - Dependencies: `ChatPanelView.enqueueLocalToolApprovals`.
    package func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
        guard view.appState.environment.turnPhases.isActive(turn) else { return }
        view.enqueueLocalToolApprovals(approvals, assistantID: assistantID, sessionID: turn.sessionID, turn: turn)
    }

    /// - Input: карточка и id сообщения.
    /// - Output: вердикт пользователя.
    /// - What: ждёт ответ на показанную карточку.
    /// - Dependencies: `ChatPanelView.awaitLocalToolApproval`.
    package func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool {
        let center = view.appState.environment.turnPhases
        guard center.isActive(turn), turn.assistantID?.utf8.elementsEqual(assistantID.utf8) == true,
              turn.sessionID != nil else { return false }
        let approved = await view.awaitLocalToolApproval(approval, assistantID: assistantID, turn: turn)
        return center.isActive(turn) && approved
    }

    /// - Input: exact newly registered captured question.
    /// - Output: whether the same active turn owns the visible card.
    /// - What: no replacement of a different request; recheck after the phase observer.
    /// - Dependencies: TurnPhaseCenter, exact pending UI ID.
    package func presentCapturedQuestion(_ pending: PendingQuestionRequest) -> Bool {
        let center = view.appState.environment.turnPhases
        guard center.isActive(turn),
              turn.sessionID?.utf8.elementsEqual(pending.sessionID.utf8) == true,
              view.appState.pendingQuestionRequest == nil else { return false }
        guard center.move(to: .awaitingApproval(tool: "question"), for: turn),
              center.isActive(turn), view.appState.pendingQuestionRequest == nil else { return false }
        view.presentLocalQuestion(pending, sessionID: turn.sessionID)
        return center.isActive(turn)
            && view.appState.pendingQuestionRequest?.requestID.utf8.elementsEqual(pending.requestID.utf8) == true
    }

    /// - Input: exact request ID from the retired captured mailbox lease.
    /// - Output: none.
    /// - What: an old question may remove its own card, never a replacement or another session.
    /// - Dependencies: exact UI request and phase owner.
    package func dismissCapturedQuestion(requestID: String) {
        let center = view.appState.environment.turnPhases
        if let pending = view.appState.pendingQuestionRequest {
            guard pending.requestID.utf8.elementsEqual(requestID.utf8),
                  turn.sessionID?.utf8.elementsEqual(pending.sessionID.utf8) == true else { return }
            view.presentLocalQuestion(nil)
        }
        view.appState.notificationService.remove(requestID)
        if center.isActive(turn) { center.move(to: .executingTool(tool: "question"), for: turn) }
    }

    /// - Input: вопрос или nil.
    /// - Output: нет.
    /// - What: показывает или скрывает вопрос модели.
    /// - Dependencies: `ChatPanelView.presentLocalQuestion`.
    package func presentQuestion(_ pending: PendingQuestionRequest?) {
        let center = view.appState.environment.turnPhases
        guard center.isActive(turn) else { return }
        if let pending {
            center.move(to: .awaitingApproval(tool: "question"), for: turn)
            view.presentLocalQuestion(pending, sessionID: turn.sessionID)
        } else if view.appState.pendingQuestionRequest?.sessionID == turn.sessionID {
            view.presentLocalQuestion(nil)
            center.move(to: .executingTool(tool: "question"), for: turn)
        }
    }
}

extension ChatPanelView {
    /// - Input: состояние хода.
    /// - Output: накопленный reasoning или nil.
    /// - What: склеивает порции reasoning для живого показа.
    /// - Dependencies: `DirectTurnEngineState.reasoningChunks`.
    private func reasoningText(_ state: DirectTurnEngineState) -> String? {
        state.reasoningChunks.isEmpty ? nil : state.reasoningChunks.joined()
    }

    /// - Input: accepted reasoning delta for this attempt and its exact active row owner.
    /// - Output: current reasoning attached to that row before the user can Stop.
    /// - What: retire only the installed host waiting body, never provider prose;
    ///   keep the timeline in the same order as a text delta.
    /// - Dependencies: DirectTurnEngineState, MessageStore, AssistantTurnPartsLogic.
    @MainActor
    private func retainLiveEngineReasoning(_ chunk: String, state: DirectTurnEngineState,
                                            turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) {
        guard !chunk.isEmpty else { return }
        state.reasoningChunks.append(chunk)
        if state.reasoningStartedAt == nil { state.reasoningStartedAt = Date() }
        guard let reasoning = reasoningText(state),
              !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = messageStore.updateLiveAssistantReply(for: turn, phases: phases) { row in
            if let waiting = state.installedWaitingBody, row.content.utf8.elementsEqual(waiting.utf8) {
                row.content = ""
            }
            state.installedWaitingBody = nil
            row.reasoning = reasoning
            row.reasoningStartedAt = state.reasoningStartedAt
            row.reasoningEndedAt = nil
            let parts = AssistantTurnPartsLogic.directStreamingParts(timeline: state.timelineParts,
                reasoning: reasoning, answer: state.finalText)
            row.parts = mergedDisplayParts(existing: row.parts, into: parts)
        }
    }

    /// - Input: событие движка, id сообщения/сессии, корень проекта, флаг
    ///   projectless, виртуальная маршрутизация исполнителя и состояние хода.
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
                                   state: DirectTurnEngineState,
                                   turn: TurnPhaseCenter.Turn,
                                   planWorkspaceRedirect: Bool = false,
                                   waitingText: String? = nil) async {
        let center = appState.environment.turnPhases
        if case .finished = event {
            // The engine emitted its final payload, but the caller still has
            // to commit it. Stop stays effective until that commit.
            guard center.isActive(turn) else { return }
        } else {
            guard center.receive(event, for: turn) else { return }
        }
        switch event {
        case .text(let text):
            state.finalText = text
            if !text.isEmpty { state.installedWaitingBody = nil }
            if let sessionID {
                appState.environment.console.store.setStatus(sessionID: sessionID, nil)
            }
            _ = messageStore.updateLiveAssistantReply(for: turn, phases: center) { msg in
                if !text.isEmpty { msg.setDirectEngineText(text, matchingWaitingBody: waitingText) }
                let parts = AssistantTurnPartsLogic.directStreamingParts(
                    timeline: state.timelineParts,
                    reasoning: reasoningText(state),
                    answer: text)
                msg.parts = mergedDisplayParts(existing: msg.parts, into: parts)
            }
        case .toolProgress(let cards):
            var cutSummary: String?
            _ = messageStore.updateLiveAssistantReply(for: turn, phases: center) { msg in
                let previousPartCount = state.timelineParts.count
                let progress = DirectWriteInterruptionDisplay.progress(
                    cards, in: &state.timelineParts, lastNotice: &state.lastNotice)
                cutSummary = progress.console
                msg.toolProgress = StreamingToolProgress(displaying: progress.live)
                if state.timelineParts.count != previousPartCount {
                    // The next iteration clears transient cards. Keep the cut note in
                    // this message's timeline so clearing/finishing can't erase it.
                    let parts = AssistantTurnPartsLogic.directStreamingParts(
                        timeline: state.timelineParts, reasoning: reasoningText(state), answer: state.finalText)
                    msg.parts = mergedDisplayParts(existing: msg.parts, into: parts)
                }
            }
            if let cutSummary { await appState.environment.console.record(sessionID, cutSummary) }
        case .reasoning(let chunk):
            retainLiveEngineReasoning(chunk, state: state, turn: turn, phases: center)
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
            let args = TurnArtifactsLogic.timelineArguments(
                tool: tool, arguments: arguments, projectRoot: projectRoot,
                planWorkspaceRedirect: planWorkspaceRedirect)
            state.timelineParts.append(.toolCall(name: tool, args: args, result: nil, callID: callID))
            // Живая карточка вызова видна до результата, а не после.
            publishTimeline(state.timelineParts, assistantID: assistantID, turn: turn)
        case .toolFinished(let tool, let callID, let result):
            let firstFinish = state.finishedCalls.insert(callID).inserted
            // Отклонённый/невалидный вызов тоже обязан попасть под спойлер
            // с причиной, а не исчезнуть.
            if !state.timelineParts.contains(where: {
                if case .toolCall(_, _, _, let id) = $0 { return id == callID }
                return false
            }) {
                state.timelineParts.append(.toolCall(name: tool, args: "", result: nil, callID: callID))
            }
            state.timelineParts = localToolParts(state.timelineParts, settingResult: result, callID: callID)
            if firstFinish, let image = BrowserChatStill.png(tool: tool, result: result) {
                let position = state.timelineParts.firstIndex {
                    if case .toolCall(_, _, _, let id) = $0 { return id == callID }
                    return false
                }
                state.timelineParts.insert(.image(base64: image, mimeType: "image/png"),
                                           at: position.map { $0 + 1 } ?? state.timelineParts.count)
            }
            publishTimeline(state.timelineParts, assistantID: assistantID, turn: turn)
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
            guard DirectWriteInterruptionDisplay.retainNotice(
                text, in: &state.timelineParts, lastNotice: &state.lastNotice) else { break }
            if let sessionID {
                appState.environment.console.store.setStatus(sessionID: sessionID, text)
            }
            await appState.environment.console.record(sessionID, text)
        case .console(let line):
            // Диагностика стрима: только консоль, без заметки в сообщении.
            if let sessionID { appState.environment.console.store.log(sessionID: sessionID, line) }
        case .rawEvents(let events):
            state.allRawEvents.append(contentsOf: events)
        case .outputLimitWarning:
            outputLimitModelParametersScope = sessionID == appState.selectedSessionID
                ? appState.modelParametersOpenScope(windowID: chatExportWindowID) : nil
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
                publishTimeline(state.timelineParts, assistantID: assistantID, turn: turn)
            }
        case .requestStarted:
            guard let sessionID, !sessionID.isEmpty,
                  turn.assistantID == assistantID, turn.sessionID == sessionID else { return }
            appState.environment.console.store.setStatus(sessionID: sessionID, nil)
            if let waitingText, !Task.isCancelled {
                // Console observers can retire the attempt after phase delivery.
                // Only its still-live assistant row may receive this waiting text.
                _ = messageStore.updateLiveAssistantReply(for: turn, phases: center) { msg in
                    if msg.content.isEmpty && state.reasoningChunks.isEmpty {
                        msg.content = waitingText
                        state.installedWaitingBody = waitingText
                    }
                }
            }
        case .retryWaiting, .externalSourceRead:
            break
        }
    }
}

/// Accept only the final PNG attachment outside the page text.
package enum BrowserChatStill {
    /// - Input: completed tool and its wrapped result.
    /// - Output: base64 for the ordinary chat collage.
    /// - What: ignores page content and other tool results.
    /// - Dependencies: ProjectWebToolExecutor.
    package static func png(tool: String, result: String) -> String? {
        guard tool == "browser_fetch" else { return nil }
        let marker = "ATTACHED_IMAGE:image/png:"
        guard let range = result.range(of: marker, options: .backwards) else { return nil }
        let prefix = result[..<range.lowerBound]
        guard prefix.isEmpty || prefix == "\n" || prefix.hasSuffix("</untrusted>\n"),
              let attachment = ProjectWebToolExecutor.parseAttachedImage(from: String(result[range.lowerBound...])),
              attachment.data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        return String(result[range.upperBound...])
    }
}
