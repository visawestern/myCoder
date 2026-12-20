import SwiftUI
import AppKit

import MyCoderCore
import MyCoderServices

extension ChatPanelView {
    /// Runs one direct OpenAI-compatible turn: history assembly, text tool
    /// protocol loop, approvals and final persistence. Extracted from
    /// `performDirectSend` to keep both functions inside the module budget.
    /// - Input: endpoint/key/model, assistant message id, session, texts, files/images, preparation, system prompt, mode, projectless flag.
    /// - Output: none (streams, executes tools, persists the assistant message).
    /// - What: runs one direct-provider turn: history assembly, text tool loop with approvals, parallel eligible calls, background-result injection and final persistence.
    /// - Dependencies: DirectChatStreamer, ProjectWebToolExecutor, messageStore, appState.
    package func runOpenAICompatibleDirectTurn(
        primary: RotationTarget,
        assistantID: String,
        sendSessionID: String?,
        turn: TurnPhaseCenter.Turn,
        finishesTurn: Bool = true,
        modelText: String,
        files: [FileInfo],
        images: [ClipboardImage],
        preparation: SendContextPreparation,
        instruction: TurnDelivery.Instruction,
        agentMode: AgentMode,
        isProjectlessTurn: Bool
    ) async {
        let baseURL = primary.baseURL
        let apiKey = primary.apiKey
        let model = primary.model
        let phases = appState.environment.turnPhases
        guard phases.isActive(turn), !Task.isCancelled else { return }
        let rotationPresentation = appState.environment.directRotationPresentation
        rotationPresentation.capture(providerID: primary.providerID, modelID: primary.model, turn: turn, phases: phases)
        defer { rotationPresentation.release(turn: turn) }
        defer {
            if Task.isCancelled, appState.endGeneration(turn, phase: .cancelled) {
                messageStore.setFinished(id: assistantID)
                if currentAssistantMessageID == assistantID {
                    appState.isLoading = false
                    currentAssistantMessageID = nil
                }
            }
        }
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
            .compactMap(\.openAICompatible)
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
        // Only publish the placeholder once a POST actually starts.
        let providerName = appState.customProviders.first(where: { $0.id == primary.providerID })?.name
        let waitingText = SendStatusText.waitingForResponse(modelID: model, providerName: providerName)
        // Direct local/OpenAI-compatible models do not execute tools
        // server-side. Run the same text-protocol loop used by the
        // the selected project, and its result is fed back so the
        // model can continue instead of stopping at a raw ```tool block.
        // Мост браузера обязателен: без него browser_fetch отвечает
        // «bridge not available» даже при живом движке (живой прогон
        // 2026-11-04: mercury-3 ушёл на web_fetch).
        // Фоновые команды приложения (книга, п. 3.4): нужны замыканиям хода
        // вне главного актора, поэтому берутся заранее.
        let backgroundCommands = appState.environment.toolServices.backgroundCommands
        var executor = ProjectWebToolExecutor.bridged(
            projectRoot: projectRoot,
            accessLevel: appState.effectiveAccessLevel,
            sessionId: sendSessionID,
            messageId: assistantID,
            isProjectless: isProjectlessTurn,
            tabKey: browserToolTabKey,
            planWorkspaceRedirect: agentMode == .plan,
            console: appState.environment.console,
            services: appState.environment.toolServices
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
        let rotationTargets = await MainActor.run { directRotationTargets(primary: primary) }
        // Один ход через общий TurnEngine (книга, п. 3.1): транспорт оборачивает
        // ротацию моделей, гейт решает по карточкам, исполнитель исполняет
        // вызовы; UI только применяет события.
        let engineState = DirectTurnEngineState()
        guard appState.environment.turnPhases.isActive(turn), !Task.isCancelled else { return }
        // Ротация, повторы и разбор стрима живут в Services; UI только
        // применяет события (книга, п. 2.2/3.1).
        let transport = RotatingChatTransport(
            targets: rotationTargets,
            currentTargets: {
                self.directRotationTargets(primary: primary)
            },
            authorizeTarget: { target in
                guard appState.environment.turnPhases.isActive(turn) else { throw CancellationError() }
                let custom = appState.customProviders
                let local = LocalProviderLogic.load(defaults: appState.defaults)
                try DirectRequestDispatch.validate(primary, custom: custom, local: local)
                try DirectRequestDispatch.validate(target, custom: custom, local: local)
            },
            onProviderHealth: { providerID, state in
                guard appState.environment.turnPhases.isActive(turn) else { return }
                appState.environment.providerHealth.record(state, providerID: providerID)
            },
            retryNow: retryNowSignal,
            consoleSessionID: sendSessionID,
            console: appState.environment.console,
            silenceMinutes: appState.settings.streamSilenceMinutes,
            reconnectSignal: streamReconnectSignal,
            onSilence: { text in
                // Тишина кончилась (пришли данные) или попытка завершилась
                // обрывом и идёт переподключение: карточка «соединение
                // молчит» больше не о текущем потоке — убираем её (п. 1.3).
                guard appState.environment.turnPhases.isActive(turn) else { return }
                if text == nil, self.currentAssistantMessageID == assistantID { self.silenceReconnectMessage = nil }
                if let sid = turn.sessionID {
                    appState.environment.console.store.setStatus(sessionID: sid, text.map { "⏳ " + $0 })
                }
            },
            onSilenceCard: { message in
                guard appState.environment.turnPhases.isActive(turn),
                      self.currentAssistantMessageID == assistantID else { return }
                self.silenceReconnectMessage = message
            },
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
            },
            quotaGate: appState.environment.quotaGate,
            cooldowns: appState.environment.modelCooldowns)
        // Решение и исполнение вызовов — в Services (книга, п. 3.1); вью
        // только показывает карточки и вопросы.
        let tools = LocalTurnToolRuntime(
            executor: executor, state: engineState, presenter: ChatApprovalPresenter(view: self, turn: turn),
            assistantID: assistantID, sessionID: sendSessionID, projectRoot: projectRoot,
            agentMode: agentMode, accessLevel: { self.appState.effectiveAccessLevel },
            phases: appState.environment.turnPhases, turn: turn)
        let planWorkspaceRedirect = executor.planWorkspaceRedirect
        let (toolExecutor, approvalGate) = tools.engineAdapters()
        // Ремонт битого текстового вызова (п. 2.4) — движок зовёт его только
        // в ходе без нативных tools (п. 2.1).
        let repairer = toolCallRepairService(sessionID: sendSessionID, model: model, turnID: assistantID).engineRepairer()
        let engine = TurnEngine(transport: transport, executor: toolExecutor, approvals: approvalGate,
                                repairer: repairer)
        let nativeTools = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: model, providerID: primary.providerID,
            providers: appState.serverProviders, customProviders: appState.customProviders))
        do {
            let completion = try await engine.run(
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
                    let finished = await backgroundCommands.snapshot(sessionID: bgSessionID)
                    return await MainActor.run {
                        guard appState.environment.turnPhases.isActive(turn) else { return [] }
                        var injected: [DirectChatMessage] = []
                        for task in finished where BackgroundCommandLogic.needsCompletionReport(
                            task, reported: engineState.reportedBackgroundIDs) {
                            engineState.reportedBackgroundIDs.insert(task.id)
                            engineState.timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                            injected.append(BackgroundCommandLogic.modelCompletionMessage(for: task))
                        }
                        return injected
                    }
                }
            ) { event in
                await self.reduceEngineEvent(
                    event, assistantID: assistantID, sessionID: sendSessionID,
                    projectRoot: projectRoot,
                    isProjectless: isProjectlessTurn,
                    state: engineState, turn: turn,
                    planWorkspaceRedirect: planWorkspaceRedirect, waitingText: waitingText)
            }
            // Финальная инъекция: фоновая задача могла завершиться уже
            // после последнего ответа модели.
            if let bgSessionID = sendSessionID {
                let finished = await backgroundCommands.snapshot(sessionID: bgSessionID)
                for task in finished where BackgroundCommandLogic.needsCompletionReport(
                    task, reported: engineState.reportedBackgroundIDs) {
                    engineState.reportedBackgroundIDs.insert(task.id)
                    engineState.timelineParts.append(BackgroundCommandLogic.completionPart(for: task))
                }
            }
            await MainActor.run {
                guard self.appState.environment.turnPhases.isActive(turn), !Task.isCancelled else { return }
                let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks)
                // This presentation receipt must match the feed chosen by update.
                // A detached or missing row can still take the old write path below.
                let ownsAssistantRow = finishesTurn && turn.sessionID != nil && turn.assistantID == assistantID
                    && turn.sessionID == sendSessionID
                    && self.messageStore.locateFeedMessage(id: assistantID)?.0 == turn.sessionID
                var didWriteOwnAssistant = false
                self.messageStore.update(id: assistantID) { msg in
                    // A synchronous change notification may have replaced the captured row.
                    didWriteOwnAssistant = ownsAssistantRow && msg.id == assistantID && msg.role == .assistant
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
                if finishesTurn {
                    let accepted = self.appState.endGeneration(turn)
                    if completion == .finalAnswer, accepted, didWriteOwnAssistant,
                       let winner = transport.lastSuccessfulAssignment() {
                        rotationPresentation.recordCompleted(winner, for: turn, didWriteOwnAssistant: true, phases: phases)
                    }
                    if self.currentAssistantMessageID == assistantID {
                        self.appState.isLoading = false
                        self.streamingText = ""
                        self.currentAssistantMessageID = nil
                    }
                }
                // Успешный ответ прямой модели — звук завершения, если нет
                // работающей цели (запрос 2026-11-13).
                self.playCompletionSoundIfIdle()
            }
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            let terminal: TurnPhase = cancelled ? .cancelled : .failed(reason: error.localizedDescription)
            await MainActor.run {
                guard self.appState.environment.turnPhases.isActive(turn) else { return }
                if finishesTurn || cancelled { self.appState.endGeneration(turn, phase: terminal) }
                if cancelled {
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
                if (finishesTurn || cancelled), self.currentAssistantMessageID == assistantID {
                    self.appState.isLoading = false
                    self.streamingText = ""
                    self.currentAssistantMessageID = nil
                }
            }
        }
}
}
