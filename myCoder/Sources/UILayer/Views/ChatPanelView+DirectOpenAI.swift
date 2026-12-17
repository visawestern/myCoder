import SwiftUI
import AppKit

extension ChatPanelView {
    /// Runs one direct OpenAI-compatible turn: history assembly, text tool
    /// protocol loop, approvals and final persistence. Extracted from
    /// `performDirectSend` to keep both functions inside the module budget.
    /// - Input: endpoint/key/model, assistant message id, session, texts, files/images, preparation, system prompt, mode, projectless flag.
    /// - Output: none (streams, executes tools, persists the assistant message).
    /// - What: runs one direct-provider turn: history assembly, text tool loop with approvals, parallel eligible calls, background-result injection and final persistence.
    /// - Dependencies: DirectChatStreamer, ProjectWebToolExecutor, messageStore, appState.
    package func runOpenAICompatibleDirectTurn(
        baseURL: String,
        apiKey: String?,
        model: String,
        assistantID: String,
        sendSessionID: String?,
        modelText: String,
        files: [FileInfo],
        images: [ClipboardImage],
        preparation: SendContextPreparation,
        sysPrompt: String,
        agentMode: AgentMode,
        isProjectlessTurn: Bool
    ) async {
        // Prior turns = everything strictly before the current user message.
        // `dropLast(2)` was wrong: a warning notice inserted before the
        // assistant placeholder cut a real answer out of history (audit P1).
        let prior = await MainActor.run { () -> [ChatHistoryBuilder.Turn] in
            let msgs = messageStore.messages(in: sendSessionID)
            let modelHistory = ConversationCompactionLogic.historyForModel(msgs)
            let history = DirectHistorySelectionLogic.priorTurns(from: modelHistory)
            // A long transcript is replaced by the ledger inside
            // `modelText`; do not also send twenty raw turns.
            guard !SendContextPreparationLogic.replacesRawHistory(
                preparation,
                priorTurnCount: history.count
            ) else { return [] }
            return history.map { ChatHistoryBuilder.Turn(role: roleString($0.role), content: $0.content, isFinished: $0.isFinished) }
        }
        // E01 (Раздел 9 п.10(c)): carry REAL image bytes to the direct
        // OpenAI-compatible path — they used to be silently dropped.
        let directParts = MessagePartsBuilder.build(text: modelText, files: files, images: images)
            .compactMap { part -> [String: Any]? in
                if part["type"] as? String == "text" {
                    return ["type": "text", "text": part["text"] as? String ?? ""]
                }
                if part["type"] as? String == "file",
                   let mime = part["mime"] as? String,
                   MessagePartsBuilder.isImageMimeType(mime),
                   let url = part["url"] as? String {
                    return ["type": "image_url", "image_url": ["url": url]]
                }
                return nil
            }
        // Tool-protocol preamble with the full tool list must reach ANY
        // delivery path as the SYSTEM message, otherwise free/API models
        // reply "I have no file access" because they never saw a tool list.
        // Built once, before context compilation, so the pack and the
        // wire carry the same instruction — see `sysPrompt` above.
        let projectRoot = await MainActor.run { appState.toolWorkingDirectory(forSession: sendSessionID) }
        let msgs = ChatHistoryBuilder.messages(
            systemPrompt: sysPrompt, priorTurns: prior, userText: modelText,
            parts: directParts.isEmpty ? nil : directParts
        )
        // Round 8 P4: show a visible waiting state (the old flow left an
        // empty streaming bubble with no indication for up to 120 s).
        let providerName = appState.customProviders.first(where: { $0.id == appState.selectedProviderID })?.name
        await MainActor.run {
            self.messageStore.update(id: assistantID) { msg in
                msg.content = SendStatusText.waitingForResponse(modelID: model, providerName: providerName)
            }
        }
        // Direct local/OpenAI-compatible models do not execute tools
        // server-side. Run the same text-protocol loop used by the
        // the selected project, and its result is fed back so the
        // model can continue instead of stopping at a raw ```tool block.
        // Мост браузера обязателен: без него browser_fetch отвечает
        // «bridge not available» даже при живом движке (живой прогон
        // 2026-11-04: mercury-3 ушёл на web_fetch).
        var executor = ProjectWebToolExecutor.bridged(
            projectRoot: projectRoot,
            accessLevel: appState.effectiveAccessLevel,
            sessionId: sendSessionID,
            messageId: assistantID,
            isProjectless: isProjectlessTurn,
            tabKey: browserToolTabKey,
            planWorkspaceRedirect: agentMode == .plan
        )
        executor.projectlessWritePrompt = { suggested in
            await self.promptCreateProjectForFileWrite(
                suggestedName: suggested,
                sessionID: sendSessionID
            )
        }
        executor.subagentLauncher = subagentLauncher(
            projectRoot: projectRoot,
            transport: routedSubagentTransport(fallback: .openAICompatible(baseURL: URL(string: baseURL) ?? URL(fileURLWithPath: "/"), apiKey: apiKey ?? "", model: model)),
            sessionID: sendSessionID,
            assistantID: assistantID,
            allowedTools: turnToolNames(agentMode: agentMode)
        )
        // Mechanical commit gate: read straight from the database so it is
        // safe off the main actor (the store itself is @MainActor).
        executor.expectedTaskGate = {
            DatabaseBridge.shared.allExpectedTasks().filter { $0.sessionID == sendSessionID }
        }
        // Предел и решения цикла — в `DirectTurnLoopLogic` (разбор
        // остановки 2026-12-12: прежние 15 шагов кончались молча).
        let maxIterations = DirectTurnLoopLogic.maxIterations
        let rotationTargets = await MainActor.run { directRotationTargets(baseURL: baseURL, apiKey: apiKey, model: model) }
        var activeModel = model
        var nudgedDanglingIntent = false
        var previousWasMalformedFeedback = false
        var conversation = msgs
        var finalText = ""
        var finalUsage: UsageCapture? = nil
        /// Raw server events across every iteration (debug button).
        var allRawEvents: [String] = []
        // Thinking channel across iterations (`reasoning_content` /
        // `reasoning` / `thinking`). It used to be dropped, so the
        // reasoning spoiler stayed empty on direct providers.
        var reasoningChunks: [String] = []
        var reasoningStartedAt: Date?
        // Chronological timeline: reasoning of an iteration, then the
        // calls that iteration requested. Keeping it interleaved is
        // what makes the chat show "thinking → tool → thinking → tool"
        // instead of one merged thinking block above every call.
        var timelineParts: [MessagePartContent] = []
        /// Фоновые задачи, чей результат уже попал в чат (wait_background
        /// или инъекция по завершении): повторно не присылаем.
        var reportedBackgroundIDs: Set<String> = []
        /// Повторы внутри хода: идентичный вызов после успеха без промежуточной
        /// мутации не запускается заново (токен-экономия, owner 2026-12-08).
        var repeatCache = ToolCallRepeatCache()
        do {
            for iteration in 0..<maxIterations {
                // Асинхронный возврат в чат (owner 2026-12-08): фоновая
                // задача, завершившаяся между итерациями, приходит модели
                // сообщением, а пользователю — текстовой частью таймлайна.
                if iteration > 0, let bgSessionID = sendSessionID {
                    let finished = await BackgroundCommandCenter.shared.snapshot(sessionID: bgSessionID)
                    for task in finished where BackgroundCommandLogic.needsCompletionReport(task, reported: reportedBackgroundIDs) {
                        reportedBackgroundIDs.insert(task.id)
                        let rendered = BackgroundCommandLogic.renderResult(
                            output: task.output, exitCode: task.exitCode ?? -1)
                        timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                        conversation.append(DirectChatMessage(
                            role: "user",
                            content: "[background result id=\(task.id)]\n" + rendered))
                    }
                }
                // Item 5: a limit moves the turn to the next model of the rotation list.
                let iterationStartedAt = Date()
                await Self.logTurnRequest(
                    iteration: iteration, model: activeModel,
                    messages: conversation, sessionID: sendSessionID)
                let nativeTools = nativeTurnTools(agentMode: agentMode)
                let result = try await streamDirectChatRotating(
                    targets: rotationTargets, messages: conversation, assistantID: assistantID,
                    sessionID: sendSessionID, timelineParts: &timelineParts,
                    activeModel: &activeModel, nativeTools: nativeTools
                )
                let response = result.content
                finalUsage = result.usage
                allRawEvents.append(contentsOf: result.rawEvents)
                if StreamDiagnostics.isEnabled {
                    StreamDiagnostics.log(
                        "[ITER] \(iteration) reasoning_bytes=\(result.reasoning?.utf8.count ?? 0) content_bytes=\(response.utf8.count)",
                        channel: .agent
                    )
                }
                await Self.logTurnResponse(
                    result, iteration: iteration,
                    startedAt: iterationStartedAt, sessionID: sendSessionID)
                if let reasoning = result.reasoning, !reasoning.isEmpty {
                    if reasoningStartedAt == nil { reasoningStartedAt = Date() }
                    reasoningChunks.append(reasoning)
                    timelineParts.append(.reasoning(reasoning))
                }
                // Ответ оборван лимитом вывода: вызовы из него НЕ исполняем
                // (половина write_file хуже, чем ничего) — note в чат,
                // объяснение модели, следующая итерация.
                if await handleCutByOutputLimit(
                    result, conversation: &conversation,
                    timelineParts: &timelineParts, assistantID: assistantID,
                    sessionID: sendSessionID) {
                    continue
                }
                // Нативные вызовы (книга, п. 2.1) идут первыми в том же пути
                // исполнения, что и текстовые: цикл не знает, откуда вызов.
                let nativeCallCount = result.toolCalls.count
                var calls = result.toolCalls.map {
                    WebToolCall(name: $0.name, arguments: $0.emulatedArguments())
                }
                calls += WebToolProtocolEmulator.parseToolCalls(from: response, modelID: activeModel, providerID: appState.selectedProviderID)
                // Ремонт вызова (п. 2.4): строки консоли, без ремонта при обрыве лимитом.
                var repairTimedOut = false
                if calls.isEmpty {
                    let repair = await repairToolCalls(
                        response: response, finishReason: result.finishReason, conversation: conversation,
                        context: ToolCallRepairContext(sessionID: sendSessionID, model: activeModel, turnID: assistantID))
                    (calls, repairTimedOut) = (repair.calls, repair.timedOut)
                }
                await Self.logParsedCalls(calls, sessionID: sendSessionID)
                let afterMalformedFeedback = previousWasMalformedFeedback
                previousWasMalformedFeedback = false
                let isLastIteration = DirectTurnLoopLogic.isLastIteration(iteration, maxIterations: maxIterations)
                if calls.isEmpty || isLastIteration {
                    if calls.isEmpty, !isLastIteration,
                       let feedback = ToolCallRepairTrace.continuationHint(
                        repairTimedOut: repairTimedOut,
                        malformedFeedback: WebToolProtocolEmulator.malformedToolBlockFeedback(from: response)) {
                        // Битый блок — тоже «прописанный» вызов: он
                        // обязан попасть под спойлер с причиной, а не
                        // исчезнуть из чата.
                        if let malformed = WebToolProtocolEmulator.malformedToolCall(from: response) {
                            timelineParts.append(UnexecutedToolCallLogic.part(
                                name: malformed.name,
                                arguments: [:],
                                callID: UUID().uuidString,
                                reason: .malformedBlock(malformed.problem)
                            ))
                            publishTimeline(timelineParts, assistantID: assistantID)
                        }
                        conversation.append(DirectChatMessage(role: "assistant", content: response))
                        conversation.append(DirectChatMessage(role: "user", content: feedback))
                        previousWasMalformedFeedback = true
                        continue
                    }
                    // «Сейчас создам файл» без блока вызова: один раз в ход
                    // просим модель выполнить объявленное, как WebChatDriver.
                    if calls.isEmpty, DirectTurnLoopLogic.shouldNudgeDanglingIntent(
                        response: response,
                        alreadyNudged: nudgedDanglingIntent,
                        hadMalformedFeedback: afterMalformedFeedback,
                        iteration: iteration,
                        maxIterations: maxIterations
                    ) {
                        nudgedDanglingIntent = true
                        let prose = ToolProtocolStripping.visibleText(from: response)
                        if !prose.isEmpty {
                            timelineParts.append(.text(prose))
                            publishTimeline(timelineParts, assistantID: assistantID)
                        }
                        conversation.append(DirectChatMessage(role: "assistant", content: response))
                        conversation.append(DirectChatMessage(role: "user", content: DanglingIntentLogic.nudgeMessage))
                        continue
                    }
                    // Лимит итераций: вызовы прописаны, но уже не
                    // будут исполнены. Показываем их спойлерами с
                    // конкретной причиной — как ошибки валидации.
                    if !calls.isEmpty {
                        let prose = ToolProtocolStripping.visibleText(from: response)
                        if !prose.isEmpty {
                            timelineParts.append(.text(prose))
                        }
                        timelineParts.append(contentsOf: UnexecutedToolCallLogic.parts(
                            for: calls,
                            reason: .iterationLimit(maxIterations)
                        ))
                        publishTimeline(timelineParts, assistantID: assistantID)
                        // Проза уже в таймлайне — ответом идёт пояснение
                        // о лимите, а не её повтор.
                        finalText = DirectTurnLoopLogic.limitNotice(maxIterations: maxIterations)
                        break
                    }
                    // Финальный текст не должен содержать сырой протокол
                    // вызова, даже если модель так и не дала ответ.
                    finalText = ToolProtocolStripping.visibleText(from: response)
                    if finalText.isEmpty, isLastIteration {
                        finalText = DirectTurnLoopLogic.limitNotice(maxIterations: maxIterations)
                    }
                    break
                }
                // Fix the model's prose for this iteration BEFORE its
                // tool calls so no server response is lost: the order is
                // reasoning → prose → calls → results → next iteration.
                // Все протоколы вызовов (DSML/```tool/Anthropic) и
                // статус-строки уходят из текста: вызовы уже
                // отрисованы отдельными tool-call частями.
                let iterationProse = ToolProtocolStripping.visibleText(from: response)
                if !iterationProse.isEmpty {
                    timelineParts.append(.text(iterationProse))
                }
                let prepared = prepareLocalToolCalls(
                    calls,
                    modelContext: response,
                    projectRoot: projectRoot,
                    accessLevel: appState.effectiveAccessLevel,
                    agentMode: agentMode, afterExternalRead: executor.untrustedSources.hasExternalRead
                )
                for item in prepared {
                    timelineParts.append(.toolCall(
                        name: item.call.name,
                        args: item.argsSummary,
                        result: item.validationError.map {
                            WebToolProtocolEmulator.validationResultText(for: $0, callName: item.call.name)
                        },
                        callID: item.callID
                    ))
                }
                publishTimeline(timelineParts, assistantID: assistantID)
                enqueueLocalToolApprovals(
                    prepared.compactMap(\.approval),
                    assistantID: assistantID
                )

                // Параллельный батч (owner 2026-12-08): независимые вызовы
                // одного ответа (чтения, wait/list_background, фоновая
                // shell-команда) исполняются конкурентно; результаты
                // применяются ниже в исходном порядке. Последовательные
                // вызовы (мутации, одобрения, интерактив) идут как раньше.
                let parallelResults = await parallelToolResults(
                    prepared, executor: executor, repeatCache: &repeatCache)
                for item in prepared {
                    if let executedResult = parallelResults[item.callID] {
                        await Self.logToolResult(
                            item.call, result: executedResult, sessionID: sendSessionID)
                    }
                }

                var resultsBlockParts: [String] = []
                for item in prepared {
                    guard !Task.isCancelled else { break }
                    // Plan mode: mutating tools are refused without a
                    // prompt — report the denial back to the model.
                    if let reason = item.denialReason {
                        resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                            name: item.call.name, result: reason
                        ) + "\n")
                        timelineParts.append(.toolCall(
                            name: item.call.name,
                            args: item.argsSummary,
                            result: reason,
                            callID: item.callID
                        ))
                        continue
                    }
                    // The out-of-project card IS this call's approval. Once
                    // it is answered the same approval id is gone from
                    // ToolApprovalCenter, so awaiting it again parked the
                    // turn forever (audit 2026-12-11, F10).
                    var approvalAlreadyAnswered = false
                    if let validationError = item.validationError {
                        switch await resolveOutOfProjectAccess(item, assistantID: assistantID) {
                        case .allowed(let grantedRoots):
                            approvalAlreadyAnswered = true
                            if let error = WebToolProtocolEmulator.validate(
                                item.call,
                                projectRoot: projectRoot,
                                accessLevel: appState.effectiveAccessLevel,
                                grantedRoots: grantedRoots
                            ) {
                                resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                                    name: item.call.name,
                                    result: WebToolProtocolEmulator.validationResultText(for: error, callName: item.call.name)
                                ) + "\n")
                                continue
                            }
                        case .denied(let message):
                            resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                                name: item.call.name, result: message
                            ) + "\n")
                            timelineParts = localToolParts(
                                timelineParts,
                                settingResult: message,
                                callID: item.callID
                            )
                            publishTimeline(timelineParts, assistantID: assistantID)
                            continue
                        case .notApplicable:
                            resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                                name: item.call.name,
                                result: WebToolProtocolEmulator.validationResultText(for: validationError, callName: item.call.name)
                            ) + "\n")
                            continue
                        }
                    }
                    if let approval = item.approval, !approvalAlreadyAnswered {
                        let approved = await awaitLocalToolApproval(
                            approval,
                            assistantID: assistantID
                        )
                        guard !Task.isCancelled else { break }
                        guard approved else {
                            let denial = "user denied permission: \(item.call.name) was not executed. Do not retry the same operation; ask the user how to proceed."
                            resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                                name: item.call.name, result: denial
                            ) + "\n")
                            timelineParts = localToolParts(
                                timelineParts,
                                settingResult: denial,
                                callID: item.callID
                            )
                            publishTimeline(timelineParts, assistantID: assistantID)
                            continue
                        }
                    }
                    // Интерактивный вопрос (ordinary API-провайдер): карточка
                    // выбора в чате, драйвер ждёт ответа пользователя.
                    // Веб-провайдеры не затрагиваются.
                    if let questionResult = await InteractiveQuestionRouter.routeIfQuestion(
                        call: item.call,
                        sessionID: sendSessionID ?? "",
                        present: { pending in
                            self.presentLocalQuestion(pending)
                        }
                    ) {
                        resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                            name: item.call.name, result: questionResult
                        ) + "\n")
                        timelineParts = localToolParts(
                            timelineParts,
                            settingResult: questionResult,
                            callID: item.callID
                        )
                        publishTimeline(timelineParts, assistantID: assistantID)
                        continue
                    }
                    if let toolResult = parallelResults[item.callID] {
                        if WebToolProtocolEmulator.canonicalized(item.call).name == WebEmulatedTool.waitBackground.rawValue,
                           let waitedID = WebToolProtocolEmulator.normalizedArguments(
                               for: .waitBackground, from: item.call.arguments)["id"] {
                            reportedBackgroundIDs.insert(waitedID)
                        }
                        resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                            name: item.call.name, result: toolResult
                        ) + "\n")
                        timelineParts = localToolParts(
                            timelineParts,
                            settingResult: toolResult,
                            callID: item.callID
                        )
                        publishTimeline(timelineParts, assistantID: assistantID)
                        continue
                    }
                    let toolResult: String
                    if let cached = repeatCache.cachedResult(for: item.call) {
                        toolResult = cached + "\n[identical call already executed in this turn — cached result returned, tool not re-run]"
                    } else {
                        // T2: одобрение красной карточки снимает повторную
                        // проверку внутренней моделью.
                        toolResult = await executor.execute(
                            item.call, userApproved: true,
                            destructiveCardApproved: item.approval?.isDestructive == true && !approvalAlreadyAnswered)
                        repeatCache.record(call: item.call, result: toolResult)
                    }
                    if WebToolProtocolEmulator.canonicalized(item.call).name == WebEmulatedTool.waitBackground.rawValue,
                       let waitedID = WebToolProtocolEmulator.normalizedArguments(
                           for: .waitBackground, from: item.call.arguments)["id"] {
                        reportedBackgroundIDs.insert(waitedID)
                    }
                    guard !Task.isCancelled else { break }
                    // U5: локальный todo_write/task_* пишет todos.json,
                    // но панель обновлялась только по SSE. Читаем
                    // сохранённый чеклист сразу после исполнения —
                    // единый источник правды для всех путей.
                    if TodoPanelSyncLogic.updatesChecklist(toolName: item.call.name) {
                        let todoItems = executor.loadTodoItems()
                        let steps = TodoPanelSyncLogic.steps(
                            fromTodoItems: todoItems
                        )
                        await MainActor.run {
                            self.appState.setSteps(steps, for: sendSessionID)
                            if !steps.isEmpty { self.appState.showGoal = true }
                            GoalPlanSyncService.sync(
                                todoItems: todoItems,
                                context: self.appState.goalContext(for: sendSessionID)
                            )
                        }
                    }
                    await Self.logToolResult(item.call, result: toolResult, sessionID: sendSessionID)
                    resultsBlockParts.append(WebToolProtocolEmulator.formatToolResult(
                        name: item.call.name, result: toolResult
                    ) + "\n")
                    timelineParts = localToolParts(
                        timelineParts,
                        settingResult: toolResult,
                        callID: item.callID
                    )
                    publishTimeline(timelineParts, assistantID: assistantID)
                }
                // Всё, что осталось без результата (отмена, не
                // дождались approve), всё равно должно быть видно
                // под спойлером с конкретной причиной.
                let unfinishedReason: ToolCallSkipReason =
                    Task.isCancelled ? .cancelled : .awaitingApproval
                var markedUnexecuted = false
                for item in prepared {
                    let handled = timelineParts.contains { part in
                        if case .toolCall(_, _, let result, let id) = part, id == item.callID {
                            return result != nil
                        }
                        return false
                    }
                    if !handled {
                        timelineParts = localToolParts(
                            timelineParts,
                            settingResult: unfinishedReason.text,
                            callID: item.callID
                        )
                        markedUnexecuted = true
                    }
                }
                if markedUnexecuted {
                    publishTimeline(timelineParts, assistantID: assistantID)
                }
                appendToolIterationToConversation(
                    response: response, result: result,
                    nativeCallCount: nativeCallCount,
                    resultsBlockParts: resultsBlockParts,
                    conversation: &conversation)
                // Если цикл закончится на этом шаге (лимит/отмена),
                // видимым текстом останется чистая проза, а не сырой
                // протокол вызова.
                finalText = iterationProse
                await MainActor.run {
                    let reasoning = DirectChatClient.mergedReasoning(reasoningChunks)
                    self.messageStore.update(id: assistantID) { msg in
                        // Никаких «⏳ Running tools...»: статус не
                        // должен застревать в сохранённом сообщении.
                        msg.content = iterationProse
                        msg.parts = mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                            timeline: timelineParts, answer: ""))
                        msg.reasoning = reasoning ?? ""
                        msg.reasoningStartedAt = reasoningStartedAt
                        msg.isStreaming = true
                    }
                }
            }
            // Финальная инъекция: фоновая задача могла завершиться уже
            // после последнего ответа модели — показываем её в чате.
            if let bgSessionID = sendSessionID {
                let finished = await BackgroundCommandCenter.shared.snapshot(sessionID: bgSessionID)
                for task in finished where BackgroundCommandLogic.needsCompletionReport(task, reported: reportedBackgroundIDs) {
                    reportedBackgroundIDs.insert(task.id)
                    timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                }
            }
            await MainActor.run {
                let reasoning = DirectChatClient.mergedReasoning(reasoningChunks)
                self.appState.isLoading = false
                self.appState.isStreaming = false
                self.streamingText = ""
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = ToolProtocolStripping.visibleText(from: finalText)
                    msg.usage = finalUsage
                    msg.rawResponses = allRawEvents.isEmpty ? nil : allRawEvents
                    msg.parts = mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                        timeline: timelineParts, answer: finalText))
                    msg.reasoning = reasoning ?? ""
                    msg.reasoningStartedAt = reasoningStartedAt
                    msg.reasoningEndedAt = reasoning == nil ? nil : Date()
                    msg.isFinished = true
                    msg.isStreaming = false
                }
                self.currentAssistantMessageID = nil
                // Успешный ответ прямой модели — звук завершения, если нет
                // работающей цели (запрос 2026-11-13).
                self.playCompletionSoundIfIdle()
            }
        } catch {
            await MainActor.run {
                self.appState.isLoading = false
                self.appState.isStreaming = false
                if Task.isCancelled || error is CancellationError {
                    // Stop pressed: keep whatever already streamed in
                    // instead of replacing it with an error.
                    self.messageStore.update(id: assistantID) { msg in
                        msg.isFinished = true
                        msg.isStreaming = false
                        // Самый полный текст из content/частей/стрима/finalText,
                        // очищенный от сырого протокола (P0).
                        let kept = MessageResponseMergeLogic.stoppedDisplayText(
                            content: msg.content,
                            parts: msg.parts,
                            streamingText: self.streamingText,
                            finalText: finalText,
                            placeholder: L.t(AppLocalizationKey.locGenerationStopped)
                        )
                        msg.content = kept
                        MessageResponseMergeLogic.upsertTextPart(&msg.parts, text: kept)
                    }
                } else {
                    self.messageStore.update(id: assistantID) { msg in
                        msg.content = "Local model error: \(error.localizedDescription)"
                        msg.isFinished = true
                        msg.isStreaming = false
                    }
                }
                self.currentAssistantMessageID = nil
            }
        }
}
}
