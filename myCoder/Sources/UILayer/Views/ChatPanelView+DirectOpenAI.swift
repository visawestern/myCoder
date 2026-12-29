import SwiftUI
import AppKit

import MyCoderCore
import MyCoderServices

extension ChatPanelView {
    /// Binds a direct turn to the chat panel and persists its final presentation.
    /// - Input: endpoint/key/model, assistant message id, session, texts, files/images, preparation, system prompt, mode, projectless flag.
    /// - Output: none (streams, executes tools, persists the assistant message).
    /// - What: captures the selection, supplies interactive approval and reduces engine events.
    /// - Dependencies: DirectTurnService, ProjectWebToolExecutor, messageStore, appState.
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
        isProjectlessTurn: Bool,
        userTimeline: TurnTimeline? = nil,
        projectContinuationHandoff: ProjectContinuationHandoff? = nil,
        projectContinuationNotice: Message? = nil
    ) async {
        let baseURL = primary.baseURL
        let apiKey = primary.apiKey
        let model = primary.model
        let phases = appState.environment.turnPhases
        guard turn.assistantID == assistantID, turn.sessionID == sendSessionID,
              phases.isActive(turn), !Task.isCancelled else { return }
        let usageRecorder = preparation.onlyCurrentRequest
            ? DirectAttemptUsageRecorder(turn: turn, store: messageStore) : nil
        let rotationPresentation = appState.environment.directRotationPresentation
        rotationPresentation.capture(providerID: primary.providerID, modelID: primary.model, turn: turn, phases: phases)
        defer { rotationPresentation.release(turn: turn) }
        defer {
            if Task.isCancelled {
                let buffer = currentAssistantTurn == turn ? streamingText : ""
                _ = commitOpenAIDirectReply(for: turn, terminal: .cancelled) { row in
                    usageRecorder?.commit(into: &row, sessionID: turn.sessionID)
                    MessageResponseMergeLogic.finalizeStoppedResponse(
                        &row, streamingText: buffer, placeholder: L.t(AppLocalizationKey.locGenerationStopped))
                }
                clearOpenAIDirectPresentation(for: turn)
            }
        }
        // Prior turns = everything strictly before the current user message.
        // `dropLast(2)` was wrong: a warning notice inserted before the
        // assistant placeholder cut a real answer out of history (audit P1).
        let prior = await MainActor.run { () -> [ChatHistoryBuilder.Turn] in
            guard !preparation.onlyCurrentRequest else { return [] }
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
            tabKey: browserToolTabKey(sessionID: sendSessionID),
            planWorkspaceRedirect: agentMode == .plan,
            console: appState.environment.console,
            services: appState.environment.toolServices
        )
        let searchOwner = appState.sessions.first(where: {
            $0.id.utf8.elementsEqual((sendSessionID ?? "").utf8)
        })
        executor.projectSearchScope = ProjectContinuationEvidence.projectSearchScope(
            session: searchOwner, registeredProjects: appState.projectRegistryEntries,
            workingDirectory: projectRoot, isProjectless: isProjectlessTurn)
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
        let rotationTargets = appState.directRotationTargets(primary: primary)
        let engineState = DirectTurnEngineState()
        guard appState.environment.turnPhases.isActive(turn), !Task.isCancelled else { return }
        // Ротация, повторы и разбор стрима живут в Services; UI только
        // применяет события (книга, п. 2.2/3.1).
        let transport = RotatingChatTransport(
            targets: rotationTargets,
            currentTargets: {
                appState.directRotationTargets(primary: primary)
            },
            authorizeTarget: { target in
                guard appState.environment.turnPhases.isActive(turn),
                      isProjectContinuationDispatchCurrent(projectContinuationHandoff, turn: turn,
                                                            knownNotice: projectContinuationNotice)
                else { throw CancellationError() }
                let custom = appState.customProviders
                let local = LocalProviderLogic.load(defaults: appState.defaults)
                try DirectRequestDispatch.validate(primary, custom: custom, local: local)
                try DirectRequestDispatch.validate(target, custom: custom, local: local)
            },
            onProviderHealth: { report in
                appState.environment.providerHealth.record(report)
            },
            usageRecorder: usageRecorder,
            retryNow: phases.retrySignal(for: turn),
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
                ? { target, error in await TurnSupportModels.live.rotationAdvice(model: target.model, error: error) }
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
        // Ремонт битого текстового вызова (п. 2.4) — движок зовёт его только
        // в ходе без нативных tools (п. 2.1).
        let planWorkspaceRedirect = executor.planWorkspaceRedirect
        let repairer = toolCallRepairService(sessionID: sendSessionID, model: model, turnID: assistantID).engineRepairer()
        let nativeTools = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: model, providerID: primary.providerID,
            providers: appState.serverProviders, customProviders: appState.customProviders))
        do {
            let completion = try await DirectTurnService.run(
                messages: msgs, model: model, nativeTools: nativeTools,
                transport: transport, tools: tools, repairer: repairer,
                sessionID: sendSessionID, phases: phases, turn: turn, backgroundCommands: backgroundCommands,
                userTimeline: userTimeline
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
            userTimeline?.beginDelivery()
            let settled = await MainActor.run {
                guard self.appState.environment.turnPhases.isActive(turn), !Task.isCancelled else { return false }
                let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks)
                let committed = self.commitOpenAIDirectReply(for: turn, terminal: finishesTurn ? .finished : nil) { msg in
                    msg.content = ToolProtocolStripping.visibleText(from: engineState.finalText)
                    msg.usage = engineState.finalUsage
                    usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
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
                    if completion == .finalAnswer, committed, let winner = transport.lastSuccessfulAssignment() {
                        rotationPresentation.recordCompleted(winner, for: turn, didWriteOwnAssistant: true, phases: phases)
                    }
                    self.clearOpenAIDirectPresentation(for: turn)
                }
                // A superseded attempt does not announce success for its successor.
                guard committed, phases.turn(for: turn.sessionID) == turn else { return false }
                if finishesTurn && completion == .finalAnswer { self.recordCompletion(turn) }
                return true
            }
            if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: settled) }
        } catch {
            userTimeline?.beginDelivery()
            let cancelled = Task.isCancelled || error is CancellationError
            await MainActor.run {
                self.settleOpenAIDirectFailure(error, cancelled: cancelled, for: turn, finishesTurn: finishesTurn,
                                               engineState: engineState, usageRecorder: usageRecorder)
            }
            if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: false) }
        }
    }

    /// - Input: actual engine failure and the original attempt, never a selected chat.
    /// - Output: updates only the same owned partial/retry state.
    /// - What: the production catch and installed-state fixture share this exact delivery path.
    /// - Dependencies: MessageStore, DirectTurnEngineState, TurnPhaseCenter.
    @MainActor
    package func settleOpenAIDirectFailure(
        _ error: Error, cancelled: Bool, for turn: TurnPhaseCenter.Turn, finishesTurn: Bool,
        engineState: DirectTurnEngineState, usageRecorder: DirectAttemptUsageRecorder?
    ) {
        let terminal: TurnPhase = cancelled ? .cancelled : .failed(reason: error.localizedDescription)
        guard self.appState.environment.turnPhases.isActive(turn) else { return }
        let closesTurn = finishesTurn || cancelled
        if cancelled {
            // Keep the owner's partial reply and finish its pending tool
            // rows before notifying terminal observers of this attempt.
            let unfinished = engineState.startedCalls.keys.filter {
                !engineState.finishedCalls.contains($0)
            }
            for callID in unfinished {
                engineState.timelineParts = localToolParts(
                    engineState.timelineParts,
                    settingResult: ToolCallSkipReason.cancelled.text,
                    callID: callID)
            }
            let buffer = self.currentAssistantTurn == turn ? self.streamingText : ""
            _ = self.commitOpenAIDirectReply(for: turn, terminal: .cancelled) { msg in
                usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
                if let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks) {
                    msg.reasoning = reasoning
                    msg.reasoningEndedAt = Date()
                }
                let parts = self.mergedDisplayParts(existing: msg.parts, into: engineState.timelineParts)
                MessageResponseMergeLogic.finalizeStoppedResponse(
                    &msg, streamingText: buffer, finalText: engineState.finalText,
                    placeholder: L.t(AppLocalizationKey.locGenerationStopped), replacementParts: parts)
            }
        } else if error is DirectStreamPartialReplyInterrupted {
            _ = self.commitOpenAIDirectReply(for: turn, terminal: closesTurn ? terminal : nil) { msg in
                usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
                MessageResponseMergeLogic.finalizeInterruptedTransportReply(
                    &msg, finalText: engineState.finalText, reasoning: engineState.reasoningChunks.joined(),
                    timeline: engineState.timelineParts, usage: engineState.finalUsage,
                    rawEvents: engineState.allRawEvents, failureNotice: error.localizedDescription,
                    reasoningStartedAt: engineState.reasoningStartedAt, finishedAt: Date())
            }
        } else {
            _ = self.commitOpenAIDirectReply(for: turn, terminal: closesTurn ? terminal : nil) { msg in
                usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
                ProjectContinuationEvidence.recordTransportFailure(
                    &msg, finalText: engineState.finalText, timeline: engineState.timelineParts,
                    reasoning: DirectChatClient.mergedReasoning(engineState.reasoningChunks),
                    reasoningStartedAt: engineState.reasoningStartedAt,
                    hostFailure: "Local model error: \(error.localizedDescription)",
                    reasoningOnlyPlaceholder: L.t(AppLocalizationKey.locGenerationStopped))
            }
        }
        if closesTurn { self.clearOpenAIDirectPresentation(for: turn) }
    }

    /// - Input: captured turn, optional terminal phase and reply fields.
    /// - Output: the current attempt's successful row delivery receipt.
    /// - What: commits the exact assistant before publishing a terminal phase;
    ///   a per-role writer without a terminal phase leaves the parent active.
    /// - Dependencies: MessageStore, AppState.endGeneration.
    @MainActor
    private func commitOpenAIDirectReply(
        for turn: TurnPhaseCenter.Turn, terminal: TurnPhase?, fill: (inout Message) -> Void
    ) -> Bool {
        let phases = appState.environment.turnPhases
        if let terminal {
            return messageStore.deliverTerminalAssistantReply(
                for: turn, phases: phases, finish: { appState.endGeneration($0, phase: terminal) }, fill: fill)
        }
        return messageStore.updateLiveAssistantReply(for: turn, phases: phases, fill: fill)
    }

    /// - Input: the turn which attempted terminal delivery.
    /// - Output: none; clears only the matching panel buffer.
    /// - What: a terminal observer may synchronously install a same-row retry.
    ///   Its turn identity, text and loading state must not be cleared here.
    /// - Dependencies: TurnPhaseCenter, currentAssistantTurn.
    @MainActor
    private func clearOpenAIDirectPresentation(for turn: TurnPhaseCenter.Turn) {
        let phases = appState.environment.turnPhases
        guard currentAssistantTurn == turn, phases.turn(for: turn.sessionID) == turn,
              !phases.isActive(turn) else { return }
        streamingText = ""
        currentAssistantMessageID = nil
        currentAssistantTurn = nil
        appState.isLoading = false
    }

    /// - Input: one turn's timer, its captured session, and commit outcome.
    /// - Output: none; appends the timing receipt once.
    /// - What: Stop may invalidate the phase reducer before teardown; logging
    ///   still goes only to the original session and never updates its phase.
    /// - Dependencies: TurnTimeline.summary, ChatConsole.record.
    package func recordDirectTiming(_ timeline: TurnTimeline, sessionID: String?, completed: Bool) async {
        if let line = timeline.summary(completed: completed) {
            await appState.environment.console.record(sessionID, line)
        }
    }
}
