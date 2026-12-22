import SwiftUI
import AppKit

import MyCoderServices

extension ChatPanelView {
    /// - Input: текст, файлы, изображения.
    /// - Output: ACP-сообщения пользователя.
    /// - What: делегирует `ACPMessageBuilder.buildUserMessage`.
    /// - Dependencies: `ACPMessageBuilder`, `ACPRequestMessage`.
    package func buildACPMessages(text: String, files: [FileInfo], images: [ClipboardImage]) -> [ACPRequestMessage] {
        let message = ACPMessageBuilder.buildUserMessage(
            text: text,
            fileNames: files.map { $0.name },
            images: images.map { (mimeType: $0.mimeType, base64: $0.base64) }
        )
        return [message]
    }

    /// - Input: ответы по вопросам.
    /// - Output: нет.
    /// - What: отправляет ответы на ожидающий запрос, если он есть.
    /// - Dependencies: `appState.pendingQuestionRequest`.
    package func submitQuestionAnswers(_ answers: [[String]]) {
        guard let pending = appState.pendingQuestionRequest,
              !pending.requestID.isEmpty else { return }
        let requestID = pending.requestID

        // Веб-драйверный интерактивный вопрос (WebQuestionCenter): ответ
        // отпускает ожидание драйвера, серверный SSE-путь не затрагивается.
        let questions = appState.environment.toolServices.questions
        if questions.current?.requestID == requestID {
            questions.resolve(requestID: requestID, answers: answers)
            appState.pendingQuestionRequest = nil
            return
        }

        let center = appState.environment.turnPhases
        guard let turn = center.turn(for: pending.sessionID), center.isActive(turn) else { return }
        Task {
            do {
                try await appState.mimoClient.replyToQuestion(requestID: requestID, answers: answers)
                await MainActor.run {
                    guard center.move(to: .requesting, for: turn) else { return }
                    if appState.pendingQuestionRequest?.requestID == requestID {
                        appState.pendingQuestionRequest = nil
                    }
                    if currentAssistantMessageID == turn.assistantID { appState.isLoading = true }
                    if let assistantID = turn.assistantID {
                        messageStore.update(id: assistantID) { msg in
                            msg.setStreaming(true)
                            msg.isFinished = false
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    guard appState.endGeneration(turn, phase: .failed(reason: error.localizedDescription)) else { return }
                    if currentAssistantMessageID == turn.assistantID { appState.isLoading = false }
                    if let assistantID = turn.assistantID {
                        messageStore.update(id: assistantID) { msg in
                            msg.content = "Question reply failed: \(error.localizedDescription)"
                            msg.setStreaming(false)
                            msg.isFinished = true
                        }
                    }
                }
            }
        }
    }

    /// «Повторить отправку»: переспрашивает запрос, на который дан этот
    /// ответ. Перед отправкой — вопрос пользователю, и отправка идёт через
    /// ОЧЕРЕДЬ (owner directive 2026-12-03): повтор не должен начинать ход,
    /// пока идёт другой.
    /// - Input: `messageID` — String
    /// - Output: нет
    /// - What: «Повторить отправку»: переспрашивает запрос, на который дан этот ответ. Перед отправкой — вопрос пользователю, и отправка идёт через ОЧЕРЕДЬ (owner directive 2026-12-03): повтор не должен начинать ход, пока идёт другой.
    /// - Dependencies: `MessageEditLogic.draft`, `MessageSendValidation.canSend`, `RetryConfirmation`
    @MainActor
    package func retryAssistantMessage(messageID: String) {
        guard let visit = currentRetryDialogVisit(),
              let index = messageStore.messages.firstIndex(where: { $0.id == messageID }) else { return }
        for i in (0..<index).reversed() where messageStore.messages[i].role == .user {
            let prompt = messageStore.messages[i]
            // Подтверждение перед отправкой: повтор тратит ход модели, а
            // случайный клик не должен этого делать.
            let preview = MessageEditLogic.draft(from: prompt)
            guard MessageSendValidation.canSend(
                text: preview.text,
                images: preview.images,
                files: preview.files
            ) else { return }
            retryDialog.offer(RetryConfirmation(
                messageID: prompt.id,
                visit: visit,
                prompt: preview.text,
                files: preview.files,
                images: preview.images
            ))
            return
        }
    }

    /// - Input: the panel's current selection and visible feed.
    /// - Output: comparable visit receipt while the writable chat agrees with the feed.
    /// - What: rejects A → B → A and a replaced panel/workspace before an alert action can dispatch.
    /// - Dependencies: MessageStore.partsHydrationVisitID, SessionRecordsState, WorkspaceTabsState.
    @MainActor
    private func currentRetryDialogVisit() -> RetryDialogVisit? {
        guard let sessionID = messageStore.currentSessionID, !sessionID.isEmpty,
              appState.selectedSessionID == sessionID,
              SubagentChatAccessLogic.canCompose(appState.selectedSession) else { return nil }
        return RetryDialogVisit(sessionID: sessionID, feed: ObjectIdentifier(messageStore),
                               feedVisit: messageStore.partsHydrationVisitID,
                               selectionEpoch: appState.sessionRecords.selectionEpoch,
                               workspaceVisit: appState.tabs.workspaceSelectionGeneration)
    }

    /// Подтверждённый повтор: отправляем запрос через очередь, а не мимо.
    @MainActor
    /// - Input: receipt of the modal the user confirmed.
    /// - Output: none.
    /// - What: accepts only the shown prompt, once, and preserves the send queue.
    /// - Dependencies: `ChatRetryDialog.take`, `RetryPrompt`, `MessageType`.
    package func confirmRetrySend(presentedID: RetryConfirmation.ID) {
        let visit = currentRetryDialogVisit()
        guard let confirmation = retryDialog.confirm(matching: presentedID, currentVisit: visit) else { return }
        let prompt = RetryPrompt(
            text: confirmation.prompt,
            files: confirmation.files,
            images: confirmation.images,
            type: MessageType(from: appState.agentMode),
            sessionID: confirmation.visit.sessionID
        )
        if appState.isLoading {
            // В очереди: повторить, не оборвав текущий ход, — это и есть
            // уважение очереди (owner directive 2026-12-03).
            messageQueue.enqueue(
                text: prompt.text,
                files: prompt.files,
                images: prompt.images,
                type: prompt.type,
                sessionID: prompt.sessionID
            )
            return
        }
        let targetSessionID = prompt.sessionID
        currentTask = Task.detached(priority: .userInitiated) {
            await sendDirectly(
                text: prompt.text,
                files: prompt.files,
                images: prompt.images,
                sessionID: targetSessionID
            )
        }
    }
    
    @MainActor
    /// - Input: тип события и payload.
    /// - Output: нет.
    /// - What: маршрутизирует SSE-события в состояние своего чата.
    /// - Dependencies: `appState`, `messageStore`.
    package func handleSSEEvent(type: String, payload: [String: JSONValue], turn: TurnPhaseCenter.Turn,
                                userTimeline: TurnTimeline? = nil) {
        guard let props = payload["properties"]?.objectValue else { return }
        let sessionID = props["sessionID"]?.stringValue ?? ""
        
        let turnSessionID = turn.sessionID
        let center = appState.environment.turnPhases
        guard sessionID == turnSessionID, center.isActive(turn), let assistantID = turn.assistantID else { return }
        if case .retrying = center.phase(for: turnSessionID) { return }

        // Консоль генерации: каждое принятое событие хода — строка лога.
        let consoleStore = appState.environment.console.store
        let genLog: (String, String?) -> Void = { text, streamKey in
            if let sid = turnSessionID ?? (sessionID.isEmpty ? nil : sessionID) {
                consoleStore.log(sessionID: sid, text, streamKey: streamKey)
            }
        }
        // Части сообщения пишут свои строки ниже; общая строка — для
        // остальных событий, иначе каждая дельта давала бы две записи.
        if type != "message.part.delta" && type != "message.part.updated" {
            genLog("SSE \(type)", nil)
        }

        switch type {
        case "question.asked":
            if let pending = PlanQuestionLogic.parseQuestionAskedEvent(properties: props) {
                appState.pendingQuestionRequest = pending
                pauseForPendingQuestion(turn)
                messageStore.update(id: assistantID) { msg in
                    msg.setStreaming(false)
                    msg.isFinished = false
                }
            }

        case "question.replied", "question.rejected":
            if appState.pendingQuestionRequest?.sessionID == sessionID {
                appState.pendingQuestionRequest = nil
            }
            if case .awaitingApproval = center.phase(for: turnSessionID) {
                center.move(to: .requesting, for: turn)
            }

        case "message.part.delta":
            let delta = props["delta"]?.stringValue ?? ""
            let field = props["field"]?.stringValue ?? ""
            
            if field == "text" && !delta.isEmpty {
                genLog("SSE delta text +\(delta.count) chars", "sse-delta")
                center.receive(.text(delta), for: turn)
                if let lines = messageStore.appendServeTextDelta(delta, for: turn, phases: center) {
                    if currentAssistantMessageID == assistantID, currentAssistantTurn == turn,
                       center.isActive(turn) {
                        streamingText += delta
                    }
                    for line in lines { genLog(line, nil) }
                }
            }

        case "message.part.updated":
            guard let part = props["part"]?.objectValue,
                  let partType = part["type"]?.stringValue else { break }

            if partType == "text" || partType == "reasoning" {
                let isReasoning = partType == "reasoning"
                guard let text = part["text"]?.stringValue,
                      let snapshot = messageStore.applyServeTextSnapshot(
                        text, reasoning: isReasoning, for: turn, phases: center),
                      center.isActive(turn) else { break }
                guard center.receive(isReasoning ? .reasoning(text) : .text(text), for: turn),
                      center.isActive(turn) else { break }
                if !isReasoning {
                    genLog("part text \(text.count) chars", "part-text")
                    if currentAssistantMessageID == assistantID, currentAssistantTurn == turn { streamingText = text }
                }
                for line in snapshot.progress { genLog(line, nil) }
                syncExecutionSteps(from: snapshot.parts, sessionID: sessionID)
                break
            }

            messageStore.update(id: assistantID) { msg in
                if let parsed = PlanQuestionLogic.parseOpenCodeToolPart(part) {
                    msg.toolProgress = StreamingToolProgress()
                    PlanQuestionLogic.upsertToolCall(
                        &msg.parts,
                        name: parsed.toolName,
                        args: parsed.argsJSON,
                        result: parsed.result,
                        callID: parsed.callID
                    )
                    if PlanQuestionLogic.isQuestionTool(parsed.toolName), parsed.isPending, !parsed.questions.isEmpty {
                        msg.setStreaming(false)
                        msg.isFinished = false
                        self.pauseForPendingQuestion(turn)
                    }
                    self.syncExecutionSteps(from: msg.parts, sessionID: sessionID)
                    return
                }

                switch partType {
                case "tool-invocation", "tool-call":
                    let toolName = part["toolName"]?.stringValue ?? part["name"]?.stringValue ?? "tool"
                    let input = part["input"]?.stringValue ?? part["args"]?.stringValue ?? part["arguments"]?.stringValue ?? "{}"
                    let result = part["result"]?.stringValue
                    let progressCalls = result == nil ? [NativeToolCall(name: toolName, arguments: input)] : []
                    for line in msg.toolProgress.update(text: "", calls: progressCalls) { genLog(line, nil) }
                    genLog("tool \(toolName) "
                        + (result.map { "result \($0.count) chars" } ?? "pending")
                        + " callID=\(part["callID"]?.stringValue ?? part["id"]?.stringValue ?? "-")", nil)
                    PlanQuestionLogic.upsertToolCall(&msg.parts, name: toolName, args: input, result: result, callID: part["callID"]?.stringValue ?? part["id"]?.stringValue)
                    if PlanQuestionLogic.isQuestionTool(toolName), result == nil {
                        msg.setStreaming(false)
                        msg.isFinished = false
                        self.pauseForPendingQuestion(turn)
                    }
                    if toolName.lowercased() == "todowrite",
                       let steps = SessionPlanParser.steps(fromTodoWriteJSON: input) {
                        appState.setSteps(steps, for: sessionID)
                        appState.showGoal = true
                        GoalPlanSyncService.sync(
                            steps: steps,
                            context: appState.goalContext(for: sessionID)
                        )
                    }
                case "step-start":
                    genLog("step-start", nil)
                    msg.parts.append(.stepStart)
                    appState.showGoal = true
                case "step-finish":
                    genLog("step-finish", nil)
                    msg.parts.append(.stepFinish)
                default:
                    break
                }
                self.syncExecutionSteps(from: msg.parts, sessionID: sessionID)
            }
            
        case "session.status":
            if props["status"]?["type"] == "idle" {
                finishStreaming(turn, userTimeline: userTimeline)
            }
            
        case "session.idle":
            finishStreaming(turn, userTimeline: userTimeline)
            
        case "message.updated":
            guard let info = props["info"]?.objectValue,
                  info["role"]?.stringValue == "assistant",
                  let messageID = info["id"]?.stringValue else { break }
            let finished = info["finish"]?.stringValue == "stop"
            if messageStore.applyServeMessageMetadata(
                serverID: messageID, finished: finished, for: turn, phases: center), finished {
                genLog("message.updated finish=stop", nil)
            }

        default:
            break
        }
    }
    
    @MainActor
    /// - Input: нет.
    /// - Output: нет.
    /// - What: логирует паузу текущего хода из-за ожидающего вопроса.
    /// - Dependencies: `messageStore`, `currentAssistantMessageID`, `GenerationLogStore`.
    package func pauseForPendingQuestion(_ turn: TurnPhaseCenter.Turn) {
        appState.environment.turnPhases.move(to: .awaitingApproval(tool: "question"), for: turn)
        if let sid = turn.sessionID {
            appState.environment.console.store.log(sessionID: sid, "pause: pending question")
        }
        if currentAssistantMessageID == turn.assistantID { appState.isLoading = false }
    }

    @MainActor
    /// - Input: части и id сессии.
    /// - Output: нет.
    /// - What: синхронизирует шаги выполнения с appState.
    /// - Dependencies: `ExecutionStepSyncLogic.steps`, `appState.setSteps`.
    package func syncExecutionSteps(from parts: [MessagePartContent], sessionID: String?) {
        let existing = appState.steps(for: sessionID)
        let synced = ExecutionStepSyncLogic.steps(from: parts, existing: existing)
        guard !synced.isEmpty else { return }
        appState.setSteps(
            ExecutionStepSyncLogic.mergedSteps(existing: existing, incoming: synced),
            for: sessionID
        )
        appState.showGoal = true
    }

    @MainActor
    /// - Input: нет.
    /// - Output: нет.
    /// - What: завершает стриминг своего чата, не реагируя на вопрос другого.
    /// - Dependencies: `messageStore`, `appState.selectedSession`, `currentAssistantMessageID`.
    package func finishStreaming(_ turn: TurnPhaseCenter.Turn, userTimeline: TurnTimeline? = nil) {
        guard let assistantID = turn.assistantID,
              appState.environment.turnPhases.isActive(turn) else { return }
        let turnSessionID = turn.sessionID
        // A question pauses only its own chat. Another chat's question must not
        // keep this turn marked as streaming forever.
        guard appState.pendingQuestionRequest?.sessionID != turnSessionID else { return }
        userTimeline?.beginDelivery()
        let ownsBuffers = currentAssistantMessageID == assistantID
        if ownsBuffers {
            appState.isLoading = false
            sseClient.disconnect()
        }

        let currentMessage = messageStore.message(id: assistantID)
        let hasToolActivity = currentMessage?.parts.contains { part in
            switch part {
            case .toolCall, .stepStart, .stepFinish:
                return true
            case .text, .reasoning, .image, .routeInfo, .compiledContext, .orchestratorNote, .contextAssembly:
                return false
            }
        } ?? false
        let lastStream = ownsBuffers ? streamingText : ""
        let completedText = ProviderResponseValidationLogic.serveCompletionText(
            message: currentMessage, streamingText: lastStream)
        let isEmptyCompletion = ProviderResponseValidationLogic.shouldReportEmptyCompletion(
            text: completedText,
            reasoning: currentMessage?.reasoning,
            hasToolActivity: hasToolActivity
        )

        appState.endGeneration(turn, phase: isEmptyCompletion
            ? .failed(reason: ProviderResponseValidationLogic.emptyCompletionMessage) : .finished)
        messageStore.setFinished(id: assistantID)
        if let sid = turnSessionID {
            appState.environment.console.store.log(
                sessionID: sid,
                "finish streaming (empty=\(isEmptyCompletion))")
        }
        if isEmptyCompletion {
            messageStore.update(id: assistantID) { msg in
                msg.content = ProviderResponseValidationLogic.emptyCompletionMessage
                msg.isFinished = true
                msg.setStreaming(false)
            }
        } else if lastStream.isEmpty {
            messageStore.update(id: assistantID) { msg in
                if msg.content.isEmpty {
                    msg.content = L.t(AppLocalizationKey.locTaskCompletedMessage)
                }
            }
        }
        if ownsBuffers {
            streamingText = ""
            currentAssistantMessageID = nil
        }
        appState.scheduleGitRefresh(sessionID: turnSessionID)
        // Ход закончился: звук играет только если это был успешный ответ и
        // нет работающей цели (запрос 2026-11-13).
        playCompletionSoundIfIdle(endedWithError: isEmptyCompletion)
    }
}

/// Готовый к отправке запрос повтора.
package struct RetryPrompt {
    package let text: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package let type: MessageType
    package let sessionID: String?

    package init(text: String, files: [FileInfo], images: [ClipboardImage], type: MessageType, sessionID: String? = nil) {
        self.text = text
        self.files = files
        self.images = images
        self.type = type
        self.sessionID = sessionID
    }
}
