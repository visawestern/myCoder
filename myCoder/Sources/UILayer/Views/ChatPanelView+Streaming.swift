import SwiftUI
import AppKit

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
        if WebQuestionCenter.shared.current?.requestID == requestID {
            WebQuestionCenter.shared.resolve(requestID: requestID, answers: answers)
            appState.pendingQuestionRequest = nil
            return
        }

        Task {
            do {
                try await appState.mimoClient.replyToQuestion(requestID: requestID, answers: answers)
                await MainActor.run {
                    appState.pendingQuestionRequest = nil
                    appState.isLoading = true
                    appState.beginGeneration(sessionID: messageStore.currentSessionID)
                    if let assistantID = currentAssistantMessageID {
                        messageStore.update(id: assistantID) { msg in
                            msg.setStreaming(true)
                            msg.isFinished = false
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    appState.isLoading = false
                    appState.endGeneration(sessionID: messageStore.currentSessionID)
                    if let assistantID = currentAssistantMessageID {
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
    package func retryAssistantMessage(messageID: String) {
        guard let index = messageStore.messages.firstIndex(where: { $0.id == messageID }) else { return }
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
            retryConfirmation = RetryConfirmation(
                messageID: prompt.id,
                prompt: preview.text,
                files: preview.files,
                images: preview.images
            )
            return
        }
    }

    /// Подтверждённый повтор: отправляем запрос через очередь, а не мимо.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Подтверждённый повтор: отправляем запрос через очередь, а не мимо.
    /// - Dependencies: `RetryPrompt`, `MessageType`
    package func confirmRetrySend() {
        guard let confirmation = retryConfirmation else { return }
        retryConfirmation = nil
        let prompt = RetryPrompt(
            text: confirmation.prompt,
            files: confirmation.files,
            images: confirmation.images,
            type: MessageType(from: appState.agentMode),
            sessionID: messageStore.currentSessionID ?? appState.selectedSession?.id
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
        let targetSessionID = messageStore.currentSessionID ?? appState.selectedSession?.id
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
    package func handleSSEEvent(type: String, payload: [String: Any]) {
        guard let props = payload["properties"] as? [String: Any] else { return }
        let sessionID = props["sessionID"] as? String ?? ""
        
        // Events belong to the chat that started the turn, which may not be the
        // chat on screen while it streams in the background. Accept events for
        // the turn's session and for the visible one; drop everything else.
        let turnSessionID = messageStore.sessionID(owningMessageID: currentAssistantMessageID ?? "")
        guard sessionID == turnSessionID || sessionID == messageStore.currentSessionID else { return }

        // Консоль генерации: каждое принятое событие хода — строка лога.
        let genLog: (String, String?) -> Void = { text, streamKey in
            if let sid = turnSessionID ?? (sessionID.isEmpty ? nil : sessionID) {
                GenerationLogStore.shared.log(sessionID: sid, text, streamKey: streamKey)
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
                pauseForPendingQuestion()
                if let assistantID = currentAssistantMessageID {
                    messageStore.update(id: assistantID) { msg in
                        msg.setStreaming(false)
                        msg.isFinished = false
                    }
                }
            }

        case "question.replied", "question.rejected":
            if appState.pendingQuestionRequest?.sessionID == sessionID {
                appState.pendingQuestionRequest = nil
            }

        case "message.part.delta":
            let delta = props["delta"] as? String ?? ""
            let field = props["field"] as? String ?? ""
            
            if field == "text" && !delta.isEmpty {
                genLog("SSE delta text +\(delta.count) chars", "sse-delta")
                streamingText += delta
                messageStore.update(id: currentAssistantMessageID ?? "") { msg in
                    msg.content = streamingText
                    for line in msg.toolProgress.update(text: streamingText) { genLog(line, nil) }
                }
            }

        case "message.part.updated":
            guard let part = props["part"] as? [String: Any],
                  let partType = part["type"] as? String else { break }

            messageStore.update(id: currentAssistantMessageID ?? "") { msg in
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
                        self.pauseForPendingQuestion()
                    }
                    self.syncExecutionSteps(from: msg.parts, sessionID: sessionID)
                    return
                }

                switch partType {
                case "text":
                    if let text = part["text"] as? String, !text.isEmpty {
                        genLog("part text \(text.count) chars", "part-text")
                        streamingText = text
                        msg.content = text
                        for line in msg.toolProgress.update(text: text) { genLog(line, nil) }
                        MessageResponseMergeLogic.upsertTextPart(&msg.parts, text: text)
                    }
                case "reasoning":
                    if let text = part["text"] as? String, !text.isEmpty {
                        msg.reasoning = text
                        MessageResponseMergeLogic.upsertReasoningPart(&msg.parts, text: text)
                    }
                case "tool-invocation", "tool-call":
                    let toolName = part["toolName"] as? String ?? part["name"] as? String ?? "tool"
                    let input = part["input"] as? String ?? part["args"] as? String ?? part["arguments"] as? String ?? "{}"
                    let result = part["result"] as? String
                    let progressCalls = result == nil ? [NativeToolCall(name: toolName, arguments: input)] : []
                    for line in msg.toolProgress.update(text: "", calls: progressCalls) { genLog(line, nil) }
                    genLog("tool \(toolName) "
                        + (result.map { "result \($0.count) chars" } ?? "pending")
                        + " callID=\(part["callID"] as? String ?? part["id"] as? String ?? "-")", nil)
                    PlanQuestionLogic.upsertToolCall(&msg.parts, name: toolName, args: input, result: result, callID: part["callID"] as? String ?? part["id"] as? String)
                    if PlanQuestionLogic.isQuestionTool(toolName), result == nil {
                        msg.setStreaming(false)
                        msg.isFinished = false
                        self.pauseForPendingQuestion()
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
            if let status = props["status"] as? [String: String],
               status["type"] == "idle" {
                finishStreaming()
            }
            
        case "session.idle":
            finishStreaming()
            
            case "message.updated":
                if let info = props["info"] as? [String: Any],
                   let role = info["role"] as? String,
                   role == "assistant",
                   let messageID = info["id"] as? String {
                    let updateID = SessionSendLogic.assistantUpdateID(
                        localID: currentAssistantMessageID,
                        serverID: messageID
                    )
                    if let localID = currentAssistantMessageID, localID != messageID {
                        // Keep the local placeholder as the live update key and
                        // remember the server ID for DB reconciliation.
                        messageStore.update(id: localID) { msg in
                            msg.serverID = messageID
                            if msg.content.isEmpty {
                                msg.content = streamingText
                            }
                        }
                    }
                    currentAssistantMessageID = updateID
                    if let finish = info["finish"] as? String, finish == "stop" {
                        genLog("message.updated finish=stop", nil)
                        messageStore.setFinished(id: updateID)
                    }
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
    package func pauseForPendingQuestion() {
        if let sid = messageStore.sessionID(owningMessageID: currentAssistantMessageID ?? "")
            ?? messageStore.currentSessionID {
            GenerationLogStore.shared.log(sessionID: sid, "pause: pending question")
        }
        appState.isLoading = false
        appState.endGeneration(sessionID: messageStore.currentSessionID)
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
    package func finishStreaming() {
        let assistantID = currentAssistantMessageID ?? ""
        let turnSessionID = messageStore.sessionID(owningMessageID: assistantID)
            ?? appState.selectedSession?.id
        // A question pauses only its own chat. Another chat's question must not
        // keep this turn marked as streaming forever.
        guard appState.pendingQuestionRequest?.sessionID != turnSessionID else { return }
        appState.isLoading = false
        appState.endGeneration(sessionID: messageStore.currentSessionID)
        sseClient.disconnect()

        let currentMessage = messageStore.message(id: assistantID)
        let hasToolActivity = currentMessage?.parts.contains { part in
            switch part {
            case .toolCall, .stepStart, .stepFinish:
                return true
            case .text, .reasoning, .image, .routeInfo, .compiledContext, .orchestratorNote, .contextAssembly:
                return false
            }
        } ?? false
        let storedContent = currentMessage?.content
        let isThinkingPlaceholder = storedContent?.hasPrefix("Thinking…") == true
        let completedText: String? = streamingText.isEmpty
            ? (isThinkingPlaceholder ? nil : storedContent)
            : streamingText
        let isEmptyCompletion = ProviderResponseValidationLogic.shouldReportEmptyCompletion(
            text: completedText,
            reasoning: currentMessage?.reasoning,
            hasToolActivity: hasToolActivity
        )

        messageStore.setFinished(id: assistantID)
        if let sid = turnSessionID {
            GenerationLogStore.shared.log(
                sessionID: sid,
                "finish streaming (empty=\(isEmptyCompletion))")
        }
        if isEmptyCompletion {
            messageStore.update(id: assistantID) { msg in
                msg.content = ProviderResponseValidationLogic.emptyCompletionMessage
                msg.isFinished = true
                msg.setStreaming(false)
            }
        } else if streamingText.isEmpty {
            messageStore.update(id: assistantID) { msg in
                if msg.content.isEmpty {
                    msg.content = L.t(AppLocalizationKey.locTaskCompletedMessage)
                }
            }
        }
        streamingText = ""
        currentAssistantMessageID = nil
        appState.scheduleGitRefresh(sessionID: turnSessionID)
        // Ход закончился: звук играет только если это был успешный ответ и
        // нет работающей цели (запрос 2026-11-13).
        playCompletionSoundIfIdle(endedWithError: isEmptyCompletion)
    }
}

/// Запрос повтора, ожидающий подтверждения пользователя.
package struct RetryConfirmation: Identifiable {
    package let messageID: String
    package let prompt: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package var id: String { messageID }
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
