import SwiftUI
import AppKit
import MyCoderCore
import MyCoderStorage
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
        historyAdmission: DirectOpenAIHistoryAdmission,
        userTimeline: TurnTimeline? = nil,
        projectContinuationHandoff: ProjectContinuationHandoff? = nil,
        projectContinuationNotice: Message? = nil,
        ordinaryPredecessorScope: OrdinaryStoredHistoryScope? = nil,
        ordinaryGuidance: OrdinaryTaskGuidanceHostInput? = nil, capturedToolRoot: String? = nil,
        pointGuidance: PointTaskGuidanceDispatchInput? = nil, editorialDispatch: PointEditorialDispatchInput? = nil,
        editLaunch: ComposerLaunchReceipt? = nil,
        capturedBrowserTab: CapturedBrowserTabKey? = nil,
        capturedRoutedRegistry: CapturedRoutedProjectRegistryWitness? = nil,
        capturedRoutedTargets: [RotationTarget]? = nil,
        routedWriterFence: RoutedWriterDispatchFence? = nil, routedWriterSession: URLSession? = nil,
        routedWriterSubagentLauncher: (@MainActor @Sendable (String, String) async -> String)? = nil,
        routedWriterRepairer: CapturedRoutedToolRepairer? = nil
    ) async {
        let model = primary.model
        let phases = appState.environment.turnPhases
        let recoveryFence = captureOrdinaryRecoveryUIFence()
        guard turn.assistantID == assistantID, turn.sessionID == sendSessionID,
              phases.isActive(turn), !Task.isCancelled else { return }
        let usageRecorder = preparation.onlyCurrentRequest
            ? DirectAttemptUsageRecorder(turn: turn, store: messageStore) : nil
        let rotationPresentation = appState.environment.directRotationPresentation
        rotationPresentation.capture(providerID: primary.providerID, modelID: primary.model, turn: turn, phases: phases)
        defer { rotationPresentation.release(turn: turn) }
        let chosenProject = PendingProjectSelection()
        var deliveredOwnFinalReply = false
        // Defers run in reverse order. Unbind the original ledger before changing its owner.
        defer {
            if deliveredOwnFinalReply, chosenProject.firstWrittenFile != nil,
               let session = sendSessionID, let path = chosenProject.path, let generation = chosenProject.generation,
               phases.turn(for: session) == turn, phases.phase(for: session) == .finished,
               isCurrentProjectlessWriteSelection(sessionID: session, root: path, pending: chosenProject) {
                commitSelectedProject(session, url: URL(fileURLWithPath: path), generation: generation, pending: chosenProject)
            }
        }
        var ordinaryPresentation: OrdinaryWirePresentationBinding?
        var ordinaryPreparationRefused = false
        // Normal guidance skips the point loader; stale refusal must not end a successor compilation.
        defer {
            if !ordinaryPreparationRefused, Task.isCancelled,
               phases.committedOrdinaryTerminalState(for: turn) == nil {
                let buffer = currentAssistantTurn == turn ? streamingText : ""
                _ = commitOpenAIDirectReply(for: turn, terminal: .cancelled) { row in
                    usageRecorder?.commit(into: &row, sessionID: turn.sessionID)
                    MessageResponseMergeLogic.finalizeStoppedResponse(
                        &row, streamingText: buffer, placeholder: L.t(AppLocalizationKey.locGenerationStopped))
                }
                clearOpenAIDirectPresentation(for: turn)
            }
            if let ordinaryPresentation {
                let abandonedReservation = phases.isOrdinaryTerminalReserved(turn)
                messageStore.unbindOrdinaryWirePresentation(ordinaryPresentation)
                if abandonedReservation, phases.isActive(turn) {
                    _ = appState.endGeneration(turn, phase: .failed(reason:
                        L.t("Some message changes were not saved. Copy important text before closing the chat.")))
                    clearOpenAIDirectPresentation(for: turn)
                }
            }
        }
        let directParts = MessagePartsBuilder.build(text: modelText, files: files, images: images)
            .compactMap(\.openAICompatible)
        let nativeTools = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: model, providerID: primary.providerID,
            providers: appState.serverProviders, customProviders: appState.customProviders))
        let preparedOrdinary: PreparedOrdinaryDirectHistory?
        let msgs: [DirectChatMessage]
        let finalGuidanceReport: ContextAssemblyReport?
        let resolveGuidance: (@MainActor (OrdinaryStoredHistorySnapshot) throws -> TaskGuidanceFinalComposition.Prepared)?
        if let ordinaryGuidance {
            resolveGuidance = { snapshot in
                try ordinaryGuidance.resolve(panel: self, primary: primary, snapshot: snapshot,
                    turn: turn, phases: phases, instruction: instruction, nativeTools: nativeTools)
            }
        } else {
            resolveGuidance = nil
        }
        if case .ordinary(let ordinaryHistoryInput) = historyAdmission {
            do {
                guard finishesTurn, !preparation.onlyCurrentRequest, let ordinaryPredecessorScope,
                      isSettledOrdinaryPredecessorCurrent(ordinaryPredecessorScope, sessionID: sendSessionID)
                else { throw OrdinaryDirectHistoryFailure.missingOwner }
                let complete = try await OrdinaryDirectHistorySendService.prepare(ordinaryHistoryInput, turn: turn,
                    modelText: modelText, directParts: directParts, system: instruction.text,
                    dialect: nativeTools == nil ? .text : .native, bridge: appState.databaseBridge,
                    store: messageStore, phases: phases, expectedScope: ordinaryPredecessorScope,
                    diagnostics: appState.environment.requestDiagnostics,
                    resolveGuidance: resolveGuidance)
                if let ordinaryGuidance {
                    guard let final = complete.taskGuidance,
                          ordinaryGuidance.currentScope(panel: self, primary: primary) != nil
                    else {
                        ordinaryPreparationRefused = true
                        let reason = OrdinaryHistoryFailureCopy.preparationUnavailable(appState.appLanguage)
                        Self.retireOrdinaryPreparationRefusal(admission: historyAdmission, prepared: complete,
                            turn: turn, phases: phases, appState: appState, messageStore: messageStore, reason: reason)
                        clearOpenAIDirectPresentation(for: turn)
                        return
                    }
                    finalGuidanceReport = await ordinaryGuidance.finishReportWithOwnedMetadata(final: final,
                        complete: complete, panel: self, primary: primary, phases: phases)
                } else {
                    finalGuidanceReport = nil
                }
                ordinaryPresentation = complete.binding
                preparedOrdinary = complete
                msgs = complete.messages
            } catch {
                // Failed durable history/owner read means zero provider calls.
                // A guidance refusal can also mean the scene/database changed;
                // never write a generic failure or cancellation into that store.
                if ordinaryGuidance != nil {
                    ordinaryPreparationRefused = true
                    let reason = OrdinaryHistoryFailureCopy.preparationUnavailable(appState.appLanguage)
                    Self.retireOrdinaryPreparationRefusal(admission: historyAdmission,
                        prepared: nil, turn: turn, phases: phases, appState: appState,
                        messageStore: messageStore, reason: reason)
                    clearOpenAIDirectPresentation(for: turn)
                    return
                }
                guard phases.isActive(turn), !Task.isCancelled else { return }
                let reason = (error as? OrdinaryDirectHistoryFailure) == .unresolvedPriorAttempt
                    ? OrdinaryHistoryFailureCopy.priorAttemptHeld(appState.appLanguage, settling: false)
                    : OrdinaryHistoryFailureCopy.preparationUnavailable(appState.appLanguage)
                _ = commitOpenAIDirectReply(for: turn, terminal: .failed(reason: reason)) { row in
                    row.content = reason
                    row.isFinished = true
                    row.setStreaming(false)
                }
                clearOpenAIDirectPresentation(for: turn)
                return
            }
        } else {
            guard ordinaryGuidance == nil else {
                ordinaryPreparationRefused = true
                let reason = OrdinaryHistoryFailureCopy.preparationUnavailable(appState.appLanguage)
                _ = phases.move(to: .failed(reason: reason), for: turn)
                clearOpenAIDirectPresentation(for: turn)
                return
            }
            guard isSettledOrdinaryPredecessorCurrent(ordinaryPredecessorScope, sessionID: sendSessionID) else {
                failUnsettledOrdinaryDispatch(turn)
                return
            }
            preparedOrdinary = nil
            finalGuidanceReport = nil
            let prior = await MainActor.run { () -> [ChatHistoryBuilder.Turn] in
                guard !preparation.onlyCurrentRequest else { return [] }
                let msgs = messageStore.messages(in: sendSessionID)
                let history = DirectHistorySelectionLogic.priorTurns(from: ConversationCompactionLogic.historyForModel(msgs))
                guard !SendContextPreparationLogic.replacesRawHistory(
                    preparation, priorTurnCount: history.count
                ) else { return [] }
                return history.map {
                    ChatHistoryBuilder.Turn(role: roleString($0.role), content: $0.content, isFinished: $0.isFinished)
                }
            }
            msgs = ChatHistoryBuilder.messages(systemPrompt: instruction.text, priorTurns: prior,
                userText: modelText, parts: directParts.isEmpty ? nil : directParts)
        }
        if let pointGuidance {
            guard preparation.onlyCurrentRequest, msgs.map(\.role) == ["system", "user"],
                  msgs[0].content.utf8.elementsEqual(pointGuidance.preflight.instruction.text.utf8),
                  msgs[1].content.utf8.elementsEqual(pointGuidance.modelText.utf8) else {
                ordinaryPreparationRefused = true
                retireUnsentPointGuidance(turn, input: pointGuidance)
                return
            }
        }
        let capturedAdmission = instruction.contract.capturedAdmission
        let projectRoot: String
        if capturedAdmission != nil {
            // The prompt and executor use the same captured root, never a later visible-chat fallback.
            projectRoot = capturedToolRoot ?? ""
        } else {
            projectRoot = await MainActor.run { appState.toolWorkingDirectory(forSession: sendSessionID) }
        }
        let providerName = appState.customProviders.first(where: { $0.id == primary.providerID })?.name
        let waitingText = SendStatusText.waitingForResponse(modelID: model, providerName: providerName)
        // Мост браузера обязателен: без него browser_fetch отвечает
        // «bridge not available» даже при живом движке (живой прогон
        // 2026-11-04: mercury-3 ушёл на web_fetch).
        let backgroundCommands = appState.environment.toolServices.backgroundCommands
        let delegation = CapturedOrchestratorToolAuthority.capture(view: self, turn: turn,
            history: historyAdmission, point: pointGuidance, predecessor: ordinaryPredecessorScope,
            projectRoot: projectRoot, mode: agentMode)
        let toolAccess: () -> AccessLevel = {
            if case .orchestrator = historyAdmission { return .askBeforeChanges }
            return appState.effectiveAccessLevel
        }
        var executor: ProjectWebToolExecutor
        if routedWriterSession != nil {
            // The offscreen native physical fixture is not a browser, external
            // project-memory or undo-profile test. Never open those shared
            // stores for a fake HTTP request; local tools still use the real gate.
            guard TestRunDetector.isRunningTests, !finishesTurn, !isProjectlessTurn,
                  capturedRoutedRegistry != nil, routedWriterFence != nil,
                  let capturedToolRoot, capturedToolRoot.utf8.elementsEqual(projectRoot.utf8),
                  projectRoot.hasPrefix("/"), projectRoot != "/" else { return }
            executor = .init(projectRoot: projectRoot, sessionId: sendSessionID, messageId: assistantID,
                accessLevel: toolAccess(), isProjectless: false,
                homeDirectory: URL(fileURLWithPath: projectRoot, isDirectory: true),
                console: appState.environment.console, services: appState.environment.toolServices)
            executor.planWorkspaceRedirect = agentMode == .plan
        } else {
            executor = .bridged(projectRoot: projectRoot, accessLevel: toolAccess(),
                sessionId: sendSessionID, messageId: assistantID, isProjectless: isProjectlessTurn,
                tabKey: capturedBrowserTab?.wireKey(forSession: sendSessionID), planWorkspaceRedirect: agentMode == .plan,
                console: appState.environment.console, services: appState.environment.toolServices)
        }
        if let request = messageStore.messages(in: sendSessionID).last(where: { $0.role == .user }) {
            executor.singleFileDeliverable = FileLengthGuardLogic.requestsSingleFile(request.content)
        }
        let searchOwner = appState.sessions.first(where: {
            $0.id.utf8.elementsEqual((sendSessionID ?? "").utf8)
        })
        executor.projectSearchScope = ProjectContinuationEvidence.projectSearchScope(
            session: searchOwner, registeredProjects: appState.projectRegistryEntries,
            workingDirectory: projectRoot, isProjectless: isProjectlessTurn)
        executor.projectlessWritePrompt = { suggested in
            await self.promptCreateProjectForFileWrite(
                suggestedName: suggested,
                sessionID: sendSessionID, pending: chosenProject
            )
        }
        executor.projectlessWriteSelectionCurrent = { root in
            phases.isActive(turn) &&
                self.isCurrentProjectlessWriteSelection(sessionID: sendSessionID, root: root, pending: chosenProject)
        }
        executor.projectlessFirstWriteCompleted = { chosenProject.recordFirstWrite($0) }
        if routedWriterSession == nil {
            if case .routed = historyAdmission, capturedAdmission != nil || routedWriterFence != nil {
                // No implicit child fallback when a captured routed owner or explicit research role is absent.
                executor.subagentLauncher = { description, prompt in
                    guard let launcher = routedWriterSubagentLauncher else { return CapturedSubagentGuidance.unavailable }
                    return await launcher(description, prompt)
                }
            } else {
                executor.subagentLauncher = taskToolSubagentLauncher(primary: primary, turn: turn, projectRoot: projectRoot,
                    instruction: instruction, preparedOrdinary: preparedOrdinary, ordinaryGuidance: ordinaryGuidance,
                    pointGuidance: pointGuidance, predecessor: ordinaryPredecessorScope)
            }
        }
        let expectedTaskBridge = appState.databaseBridge
        executor.expectedTaskGate = {
            expectedTaskBridge.allExpectedTasks().filter { $0.sessionID == sendSessionID }
        }
        let fixedGuidedRoute = ordinaryGuidance != nil || pointGuidance != nil
        let rotationTargets = capturedRoutedTargets ?? (fixedGuidedRoute ? [primary] : appState.directRotationTargets(primary: primary))
        let engineState = DirectTurnEngineState()
        guard appState.environment.turnPhases.isActive(turn), !Task.isCancelled else { return }
        let ordinaryCompaction = installedOrdinaryCompactionSession(admission: historyAdmission,
            prepared: preparedOrdinary, fence: recoveryFence, phases: phases)
        if case .ordinary = historyAdmission, ordinaryCompaction == nil {
            // No physical request/H05 terminal: a stale database cannot receive generic failure or cancellation.
            ordinaryPreparationRefused = true
            let reason = OrdinaryHistoryFailureCopy.preparationUnavailable(appState.appLanguage)
            Self.retireOrdinaryPreparationRefusal(admission: historyAdmission,
                prepared: preparedOrdinary, turn: turn, phases: phases,
                appState: appState, messageStore: messageStore, reason: reason)
            clearOpenAIDirectPresentation(for: turn)
            return
        }
        let guidanceDispatchFence = ordinaryGuidance == nil ? nil : OrdinaryTaskGuidanceDispatchFence()
        let pointFence = pointGuidance == nil ? nil : PointTaskGuidanceDispatchFence()
        let editorialFence = editorialDispatch.map { PointEditorialDispatchFence(input: $0) }
        let guidanceReviewCandidate = ChatCompletionCandidate.current
        let fallbackTransport: any DirectChatTransport
        if routedWriterSession == nil {
            fallbackTransport = URLSessionDirectChatTransport()
        } else {
            fallbackTransport = RoutedWriterSyntheticNoFallback()
        }
        let transport = RotatingChatTransport(
            targets: rotationTargets,
            currentTargets: {
                capturedRoutedTargets ?? (fixedGuidedRoute ? [primary] : appState.directRotationTargets(primary: primary))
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
                try authorizeCapturedRoutedDispatch(target, registry: capturedRoutedRegistry, targets: capturedRoutedTargets,
                    turn: turn, toolRoot: capturedToolRoot, predecessor: ordinaryPredecessorScope)
                try routedWriterFence?.authorize(target)
                if let preparedOrdinary {
                    try preparedOrdinary.admitDispatch(store: messageStore, phases: phases)
                    if let ordinaryGuidance, let guidanceDispatchFence {
                        try guidanceDispatchFence.authorize(ordinaryGuidance, panel: self, primary: primary, target: target)
                    }
                } else if !isSettledOrdinaryPredecessorCurrent(ordinaryPredecessorScope, sessionID: sendSessionID) {
                    throw OrdinaryDirectHistoryFailure.unresolvedPriorAttempt
                }
                try editorialFence?.authorize(panel: self, turn: turn, modelText: modelText)
                if let pointGuidance, let pointFence {
                    guard preparedOrdinary == nil, preparation.onlyCurrentRequest else { throw DirectRouteInvalidated() }
                    try pointFence.authorize(pointGuidance, panel: self, turn: turn, primary: primary, target: target,
                        instruction: instruction, nativeTools: nativeTools, modelText: modelText)
                }
            },
            onProviderHealth: { report in
                appState.environment.providerHealth.record(report)
            },
            usageRecorder: usageRecorder,
            ordinaryCompaction: ordinaryCompaction,
            session: routedWriterSession,
            requestSettings: .init(defaults: appState.defaults, providers: appState.customProviders),
            diagnostics: routedWriterSession == nil ? appState.environment.requestDiagnostics : .disabled,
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
            advisor: historyAdmission.usesOrchestratorAdvice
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
            fallbackTransport: fallbackTransport,
            quotaGate: appState.environment.quotaGate,
            cooldowns: appState.environment.modelCooldowns)
        var localEditCurrent: (@MainActor () -> Bool)?
        if case .orchestrator = historyAdmission, delegation == nil, let editLaunch,
           let scope = ordinaryPredecessorScope, let root = capturedToolRoot,
           root.utf8.elementsEqual(projectRoot.utf8), agentMode == .build, !isProjectlessTurn,
           editLaunch.permitsProjectEdit(self, scope: scope, root: root) {
            localEditCurrent = { editLaunch.permitsProjectEdit(self, scope: scope, root: root) }
        }
        let tools = LocalTurnToolRuntime(
            executor: executor, state: engineState,
            presenter: ChatApprovalPresenter(view: self, turn: turn, delegation: delegation),
            assistantID: assistantID, sessionID: sendSessionID, projectRoot: projectRoot,
            agentMode: agentMode, accessLevel: toolAccess,
            phases: appState.environment.turnPhases, turn: turn, advertisedTools: capturedAdmission,
            capturedScopeCurrent: {
                guard routedWriterFence?.currentAfterDispatch() != false else { return false }
                return self.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: capturedToolRoot,
                    isProjectless: isProjectlessTurn, predecessor: ordinaryPredecessorScope,
                    preparedOrdinary: preparedOrdinary, handoff: projectContinuationHandoff,
                    knownNotice: projectContinuationNotice, capturedRoutedRegistry: capturedRoutedRegistry)
            }, legacyDelegationTools: localEditCurrent == nil ? nil : CapturedTurnToolAdmission(contract: instruction.contract),
            localEditCurrent: localEditCurrent)
        let planWorkspaceRedirect = executor.planWorkspaceRedirect
        // A captured routed writer has only its originally authorized repair role.
        // A missing scope must not call the process's mutable internal model, or use
        // the engine's generated correction message as the original human request.
        let repairer: (any TurnToolCallRepairing)?
        if case .routed = historyAdmission, capturedAdmission != nil || routedWriterFence != nil {
            repairer = routedWriterRepairer
        } else if routedWriterSession == nil {
            repairer = toolCallRepairService(sessionID: sendSessionID, model: model, turnID: assistantID).engineRepairer()
        } else {
            repairer = nil
        }
        do {
            let completion = try await DirectTurnService.run(
                messages: msgs, model: model, nativeTools: nativeTools,
                transport: transport, tools: tools, repairer: repairer,
                sessionID: sendSessionID, phases: phases, turn: turn, backgroundCommands: backgroundCommands,
                userTimeline: userTimeline, historyCapture: preparedOrdinary?.capture
            ) { event in
                // Host retry/status notices can precede authorization. Actual
                // provider payloads require the same still-current admitted route.
                let mayPublish = await MainActor.run {
                    guard let routedWriterFence else { return true }
                    switch event {
                    case .retryWaiting, .notice, .console: return routedWriterFence.ownerCurrent()
                    default: return routedWriterFence.currentAfterDispatch()
                    }
                }
                guard mayPublish else { return }
                // At requestStarted the ordinary H05 capture already started.
                // The report now describes the actual frozen system, not the
                // preliminary legacy contract used during context preparation.
                if case .requestStarted = event, let guidanceDispatchFence, let preparedOrdinary, let ordinaryGuidance {
                    await MainActor.run {
                        guidanceDispatchFence.observeRequestStarted(turn: turn, phases: phases,
                            prepared: preparedOrdinary, store: self.messageStore)
                        guidanceReviewCandidate?.observeDispatchedGuidance(plan: ordinaryGuidance.provisional.plan,
                            prepared: preparedOrdinary, turn: turn, phases: phases, store: self.messageStore)
                        if let finalGuidanceReport {
                            _ = self.messageStore.updateLiveAssistantReply(for: turn, phases: phases) { row in
                                MessageResponseMergeLogic.upsertContextAssemblyPart(&row.parts, report: finalGuidanceReport)
                            }
                        }
                    }
                }
                if case .requestStarted = event {
                    await MainActor.run {
                        editorialFence?.observeRequestStarted(turn: turn, phases: phases)
                        if let pointFence, let pointGuidance {
                            pointFence.observeRequestStarted(turn: turn, phases: phases)
                            guidanceReviewCandidate?.observeDispatchedPointGuidance(pointGuidance,
                                turn: turn, physicallyStarted: pointFence.physicallyStarted)
                        }
                    }
                }
                await self.reduceEngineEvent(
                    event, assistantID: assistantID, sessionID: sendSessionID,
                    projectRoot: projectRoot,
                    isProjectless: isProjectlessTurn,
                    state: engineState, turn: turn,
                    planWorkspaceRedirect: planWorkspaceRedirect, waitingText: waitingText)
            }
            userTimeline?.beginDelivery()
            let settled = await MainActor.run {
                let durableTerminal = phases.committedOrdinaryTerminalState(for: turn)
                guard phases.isActive(turn), !Task.isCancelled || durableTerminal != nil,
                      routedWriterFence?.currentAfterDispatch() != false else { return false }
                let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks)
                let terminal: TurnPhase? = finishesTurn
                    ? (preparedOrdinary != nil && completion != .finalAnswer
                       ? .failed(reason: OrdinaryHistoryFailureCopy.noFinalAnswer(self.appState.appLanguage)) : .finished)
                    : nil
                let committed = self.commitOpenAIDirectReply(for: turn, terminal: terminal) { msg in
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
                guard committed, phases.turn(for: turn.sessionID) == turn else { return false }
                if finishesTurn && completion == .finalAnswer { self.recordCompletion(turn) }
                return preparedOrdinary == nil || completion == .finalAnswer
            }
            deliveredOwnFinalReply = settled && finishesTurn && completion == .finalAnswer
            if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: settled) }
        } catch {
            userTimeline?.beginDelivery()
            if !Task.isCancelled, routedWriterFence?.ownerCurrent() == false {
                // The presenter retires its own stale graph. Do not save a late
                // provider payload or a new generic failure into another owner.
                if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: false) }
                return
            }
            if pointFence?.physicallyStarted == false || editorialFence?.physicallyStarted == false {
                ordinaryPreparationRefused = true
                if let pointFence, !pointFence.physicallyStarted { retireUnsentPointGuidance(turn, input: pointGuidance) }
                else { editorialFence?.retire(panel: self, turn: turn) }
                if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: false) }
                return
            }
            let durableTerminal = phases.committedOrdinaryTerminalState(for: turn)
            // A cancellation after the exact completed ledger committed cannot
            // reinterpret that already accepted answer as a stopped reply.
            if durableTerminal == .completed, preparedOrdinary != nil {
                let saved = await MainActor.run {
                    guard phases.isActive(turn) else { return false }
                    let reasoning = DirectChatClient.mergedReasoning(engineState.reasoningChunks)
                    let committed = self.commitOpenAIDirectReply(for: turn, terminal: .finished) { msg in
                        msg.content = ToolProtocolStripping.visibleText(from: engineState.finalText)
                        msg.usage = engineState.finalUsage
                        usageRecorder?.commit(into: &msg, sessionID: turn.sessionID)
                        msg.rawResponses = engineState.allRawEvents.isEmpty ? nil : engineState.allRawEvents
                        msg.parts = self.mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                            timeline: engineState.timelineParts, answer: engineState.finalText))
                        msg.reasoning = reasoning ?? ""
                        msg.reasoningStartedAt = engineState.reasoningStartedAt
                        msg.reasoningEndedAt = reasoning == nil ? nil : Date()
                    }
                    if committed, let winner = transport.lastSuccessfulAssignment() {
                        rotationPresentation.recordCompleted(winner, for: turn, didWriteOwnAssistant: true, phases: phases)
                    }
                    self.clearOpenAIDirectPresentation(for: turn)
                    if committed && phases.turn(for: turn.sessionID) == turn { self.recordCompletion(turn) }
                    return committed
                }
                if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: saved) }
                return
            }
            let cancelled = error is CancellationError || (Task.isCancelled && durableTerminal == nil)
            await MainActor.run {
                self.settleOpenAIDirectFailure(error, cancelled: cancelled, for: turn, finishesTurn: finishesTurn,
                                               engineState: engineState, usageRecorder: usageRecorder,
                                               isOrdinaryHistory: preparedOrdinary != nil)
            }
            if let userTimeline { await recordDirectTiming(userTimeline, sessionID: sendSessionID, completed: false) }
        }
    }
}

/// The native writer fixture serves an explicitly scoped SSE script only.
/// Never fall back through a global proxy/credential settings resolver.
private struct RoutedWriterSyntheticNoFallback: DirectChatTransport {
    /// - Input: requested fixture URL, headers and body.
    /// - Output: nil; no fallback response.
    /// - What: deny the synthetic writer fallback POST without performing I/O.
    /// - Dependencies: DirectChatTransport contract only.
    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? { nil }

    /// - Input: requested fixture URL and headers.
    /// - Output: nil; no fallback response.
    /// - What: deny the synthetic writer fallback GET without performing I/O.
    /// - Dependencies: DirectChatTransport contract only.
    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}
