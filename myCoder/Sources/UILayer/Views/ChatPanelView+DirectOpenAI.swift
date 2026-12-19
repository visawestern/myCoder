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
        instruction: TurnDelivery.Instruction,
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
            systemPrompt: instruction.text, priorTurns: prior, userText: modelText,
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
            allowedTools: Set(instruction.contract.names)
        )
        // Mechanical commit gate: read straight from the database so it is
        // safe off the main actor (the store itself is @MainActor).
        executor.expectedTaskGate = {
            DatabaseBridge.shared.allExpectedTasks().filter { $0.sessionID == sendSessionID }
        }
        // Предел и решения цикла — в `DirectTurnLoopLogic`.
        let maxIterations = DirectTurnLoopLogic.maxIterations
        let rotationTargets = await MainActor.run { directRotationTargets(baseURL: baseURL, apiKey: apiKey, model: model) }
        // Один ход через общий TurnEngine (книга, п. 3.1): транспорт оборачивает
        // ротацию моделей, гейт решает по карточкам, исполнитель исполняет
        // вызовы; UI только применяет события.
        let engineState = DirectTurnEngineState()
        _ = engineState.phase.move(to: .preparing)
        _ = engineState.phase.move(to: .requesting)
        TurnPhaseCenter.shared.set(engineState.phase.phase, sessionID: sendSessionID)
        // Ротация, повторы и разбор стрима живут в Services; UI только
        // применяет события (книга, п. 2.2/3.1).
        let transport = RotatingChatTransport(
            targets: rotationTargets,
            currentTargets: {
                self.directRotationTargets(baseURL: baseURL, apiKey: apiKey, model: model,
                                           primaryID: rotationTargets.first?.providerID)
            },
            retryNow: retryNowSignal,
            consoleSessionID: sendSessionID,
            silenceMinutes: appState.settings.streamSilenceMinutes,
            reconnectSignal: streamReconnectSignal,
            onSilence: { text in
                // Тишина кончилась (пришли данные) или попытка завершилась
                // обрывом и идёт переподключение: карточка «соединение
                // молчит» больше не о текущем потоке — убираем её (п. 1.3).
                if text == nil { self.silenceReconnectMessage = nil }
                guard let sid = self.messageStore.sessionID(owningMessageID: assistantID)
                    ?? self.messageStore.currentSessionID else { return }
                GenerationLogStore.shared.setStatus(sessionID: sid, text.map { "⏳ " + $0 })
            },
            onSilenceCard: { message in self.silenceReconnectMessage = message },
            advisor: appState.effectiveContextMode == .orchestrator
                ? { target, error in await Self.orchestratorAdvice(model: target.model, error: error) }
                : nil,
            onSwitch: { from, to, reason in
                let note = RotatingChatTransport.note(
                    for: .switched(from: from, to: to, reason: reason))
                self.appState.recordRouteJournalEntry(TurnRouteJournalEntry(
                    id: UUID().uuidString, sessionID: sendSessionID, role: .execution,
                    assignment: ModelAssignment(providerID: from.providerID, modelID: from.model),
                    startedAt: Date(), finishedAt: Date(), inputArtifacts: [],
                    result: (reason == .recovered || reason == .priority) ? note : nil, usage: nil, rawResponses: nil,
                    error: (reason == .recovered || reason == .priority) ? nil : reason == .limit ? "limit: \(note)" : note))
            })
        let toolExecutor = ChatTurnToolExecutor { call in
            await self.engineExecute(
                call, executor: executor, sessionID: sendSessionID, state: engineState)
        }
        let approvalGate = ChatTurnApprovalGate { call, afterExternalRead in
            await self.engineApproval(
                for: call, executor: executor, assistantID: assistantID,
                projectRoot: projectRoot, agentMode: agentMode,
                modelContext: engineState.finalText,
                afterExternalRead: afterExternalRead,
                state: engineState)
        }
        // Ремонт битого текстового вызова (п. 2.4) — движок зовёт его только
        // в ходе без нативных tools (п. 2.1).
        let repairer = ChatTurnToolCallRepairer { response, finishReason, conversation in
            await self.repairToolCalls(
                response: response, finishReason: finishReason, conversation: conversation,
                context: ToolCallRepairContext(sessionID: sendSessionID, model: model, turnID: assistantID)).calls
        }
        let engine = TurnEngine(transport: transport, executor: toolExecutor, approvals: approvalGate,
                                repairer: repairer)
        let nativeTools = instruction.contract.nativeTools(supported: appState.supportsToolcallForSelection)
        do {
            try await engine.run(
                TurnRequest(
                    messages: msgs,
                    model: model,
                    parameters: ModelCallParameters(),
                    tools: nativeTools,
                    // Без нативных tools провайдер ждёт текстовый протокол.
                    toolMessageStyle: nativeTools == nil ? .text : .native),
                maxIterations: maxIterations,
                beforeIteration: {
                    guard let bgSessionID = sendSessionID else { return [] }
                    let finished = await BackgroundCommandCenter.shared.snapshot(sessionID: bgSessionID)
                    return await MainActor.run {
                        var injected: [DirectChatMessage] = []
                        for task in finished where BackgroundCommandLogic.needsCompletionReport(
                            task, reported: engineState.reportedBackgroundIDs) {
                            engineState.reportedBackgroundIDs.insert(task.id)
                            let rendered = BackgroundCommandLogic.renderResult(
                                output: task.output, exitCode: task.exitCode ?? -1)
                            engineState.timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                            injected.append(DirectChatMessage(
                                role: "user",
                                content: "[background result id=\(task.id)]\n" + rendered))
                        }
                        return injected
                    }
                }
            ) { event in
                await self.reduceEngineEvent(
                    event, assistantID: assistantID, sessionID: sendSessionID,
                    projectRoot: projectRoot,
                    isProjectless: isProjectlessTurn,
                    state: engineState)
            }
            // Финальная инъекция: фоновая задача могла завершиться уже
            // после последнего ответа модели.
            if let bgSessionID = sendSessionID {
                let finished = await BackgroundCommandCenter.shared.snapshot(sessionID: bgSessionID)
                for task in finished where BackgroundCommandLogic.needsCompletionReport(
                    task, reported: engineState.reportedBackgroundIDs) {
                    engineState.reportedBackgroundIDs.insert(task.id)
                    engineState.timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                }
            }
            await MainActor.run {
                let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks)
                self.appState.isLoading = false
                self.appState.endGeneration(sessionID: sendSessionID)
                self.streamingText = ""
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = ToolProtocolStripping.visibleText(from: engineState.finalText)
                    msg.usage = engineState.finalUsage
                    msg.rawResponses = engineState.allRawEvents.isEmpty ? nil : engineState.allRawEvents
                    msg.parts = self.mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                        timeline: engineState.timelineParts, answer: engineState.finalText))
                    msg.reasoning = reasoning ?? ""
                    msg.reasoningStartedAt = engineState.reasoningStartedAt
                    msg.reasoningEndedAt = reasoning == nil ? nil : Date()
                    msg.isFinished = true
                    msg.setStreaming(false)
                }
                self.currentAssistantMessageID = nil
                // Успешный ответ прямой модели — звук завершения, если нет
                // работающей цели (запрос 2026-11-13).
                self.playCompletionSoundIfIdle()
            }
        } catch {
            engineState.phase.move(to: Task.isCancelled || error is CancellationError
                ? .cancelled : .failed(reason: error.localizedDescription))
            TurnPhaseCenter.shared.set(engineState.phase.phase, sessionID: sendSessionID)
            // Индикатор здоровья провайдера совпадает с последним ответом.
            ProviderHealthStore.shared.record(
                ProviderHealthLogic.classify(error: error),
                providerID: appState.selectedProviderID)
            await MainActor.run {
                self.appState.isLoading = false
                self.appState.endGeneration(sessionID: sendSessionID)
                if Task.isCancelled || error is CancellationError {
                    // Stop pressed: keep whatever already streamed in
                    // instead of replacing it with an error. Начатые, но не
                    // завершённые вызовы честно помечаются отменой.
                    let unfinished = engineState.startedCalls.keys.filter {
                        !engineState.finishedCalls.contains($0)
                    }
                    for callID in unfinished {
                        engineState.timelineParts = localToolParts(
                            engineState.timelineParts,
                            settingResult: ToolCallSkipReason.cancelled.text,
                            callID: callID)
                    }
                    self.messageStore.update(id: assistantID) { msg in
                        msg.isFinished = true
                        msg.setStreaming(false)
                        // Самый полный текст из content/частей/стрима/finalText,
                        // очищенный от сырого протокола (P0).
                        let kept = MessageResponseMergeLogic.stoppedDisplayText(
                            content: msg.content,
                            parts: msg.parts,
                            streamingText: self.streamingText,
                            finalText: engineState.finalText,
                            placeholder: L.t(AppLocalizationKey.locGenerationStopped)
                        )
                        msg.content = kept
                        msg.parts = self.mergedDisplayParts(
                            existing: msg.parts, into: engineState.timelineParts)
                        MessageResponseMergeLogic.upsertTextPart(&msg.parts, text: kept)
                    }
                } else {
                    self.messageStore.update(id: assistantID) { msg in
                        msg.content = "Local model error: \(error.localizedDescription)"
                        msg.isFinished = true
                        msg.setStreaming(false)
                    }
                }
                self.currentAssistantMessageID = nil
            }
        }
}
}
