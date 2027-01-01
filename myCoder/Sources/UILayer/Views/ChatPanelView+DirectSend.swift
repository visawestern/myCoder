import SwiftUI
import AppKit
import MyCoderStorage
import MyCoderServices
extension ChatPanelView {
    /// - Input: текст, файлы, изображения, режим, параметры retry, id и время очереди. Output: нет.
    /// - What: отправляет сообщение напрямую в выбранную модель, учитывая retry-план. Dependencies: `AgentMode`, `SessionBusyRetryLogic.RetryPlan`, `ClipboardImage`, `FileInfo`.
    package func performDirectSend(
        text: String,
        files: [FileInfo],
        images: [ClipboardImage] = [],
        agentModeOverride: AgentMode? = nil,
        retryCount: Int = 0,
        retryPlan: SessionBusyRetryLogic.RetryPlan? = nil,
        retryTurn: TurnPhaseCenter.Turn? = nil,
        existingUserMessageID: String? = nil,
        sessionID explicitSessionID: String? = nil,
        queuedSince: TurnTimeline.QueueStart? = nil,
        retryTimeline: TurnTimeline? = nil,
        includeGuide: Bool? = nil, capturedPredecessor: OrdinaryStoredHistoryScope? = nil,
        queuedAdmission: QueuedDirectUserAdmission? = nil,
        composerGuidance: ComposerTaskGuidanceCapture? = nil,
        serveOrchestrator: LegacyServeOrchestratorIntake? = nil, composerLaunch: ComposerLaunchReceipt? = nil
    ) async {
        guard composerLaunch?.current(self) != false else { return }
        let slot = RoutedComposerGuidanceSlot.current
        let routedCapture = slot?.reserve(prompt: text, sessionID: explicitSessionID) == true ? slot : nil
        let promptLanguage = appState.appLanguage
        let directTimeline = retryTimeline ?? TurnTimeline(queuedSince: queuedSince)
        directTimeline.beginPreparation()
        guard let prepared = await prepareDirectSendTurn(
            text: text,
            files: files,
            images: images,
            agentModeOverride: agentModeOverride,
            retryPlan: retryPlan,
            existingUserMessageID: existingUserMessageID,
            explicitSessionID: explicitSessionID, capturedPredecessor: capturedPredecessor,
            queuedAdmission: queuedAdmission, composerGuidance: composerGuidance, serveOrchestrator: serveOrchestrator, composerLaunch: composerLaunch
        ) else {
            if Task.isCancelled {
                await recordDirectTiming(directTimeline, sessionID: explicitSessionID ?? retryPlan?.sessionID, completed: false)
            }
            return
        }
        let routedAdmission = routedCapture?.admit(panel: self, prepared: prepared)
        let assistantID = prepared.assistantID
        let selectedID = prepared.selectedID
        let messageID = prepared.messageID
        let agentMode = prepared.agentMode
        let sendOptions = prepared.sendOptions
        let route = prepared.capturedRoute.route
        let turnSessionID = prepared.turnSessionID
        let capturedProjectRoot = prepared.capturedProjectRoot
        let capturedToolRoot = prepared.capturedToolRoot
        let capturedModelID = prepared.capturedModelID
        let priorTurnsForContext = prepared.priorTurnsForContext
        let sendSessionID = prepared.sendSessionID
        let appendedUserMessageID = prepared.appendedUserMessageID
        let earlySendInfo = prepared.earlySendInfo
        // Point context replaces the old auto-search block: it ranks the index,
        // cites real lines and degrades to the raw message on failure.
        let pointContextProjectRoot = capturedProjectRoot
        // A chat without a project has no project context to collect (no warning).
        let hasProjectForContext = !pointContextProjectRoot.isEmpty
        // Do not scan the project or flash the loader when the feature is off.
        guard isSettledOrdinaryPredecessorCurrent(prepared.ordinaryPredecessorScope, sessionID: sendSessionID) else {
            reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved)
            return
        }
        let directContext = await collectDirectSendContext(
            projectRoot: pointContextProjectRoot,
            hasProject: hasProjectForContext,
            needsContextPrep: true,
            sendSessionID: sendSessionID, turnSessionID: turnSessionID,
            agentMode: agentMode, priorTurnsForContext: priorTurnsForContext,
            text: text, focusFiles: prepared.focusFiles,
            capturedMode: prepared.collectionMode, recordingOwner: prepared.collectionRecordingOwner,
            retryTurn: retryPlan == nil ? nil : retryTurn,
            projectContinuationHandoff: prepared.projectContinuationHandoff,
            ordinaryPredecessorScope: prepared.ordinaryPredecessorScope
        )
        if await abandonCancelledTurnIfNeeded(sendSessionID: sendSessionID) {
            if prepared.capturedRoute.primary != nil {
                await recordDirectTiming(directTimeline, sessionID: sendSessionID, completed: false)
            }
            return
        }
        let pointContextRecords = directContext.pointContextRecords
        let projectMemories = directContext.projectMemories
        let taskLedger = directContext.taskLedger
        let contextWarning = directContext.contextWarning
        let localPlan = directContext.localPlan
        let preparedBoard = directContext.preparedBoard
        let impactReport = directContext.impactReport
        let impactTimedOut = directContext.impactTimedOut
        // Freeze the system before compilation and send it only as its own role.
        await MainActor.run {
            appState.startContextAction(
                key: ContextAssemblyLogLogic.systemKey,
                title: ContextActionText.systemTitle,
                request: ContextActionText.systemRequest(
                    modelID: capturedModelID, projectRoot: capturedProjectRoot, mode: agentMode.rawValue),
                processing: ContextActionText.systemProcessing,
                sessionID: sendSessionID
            )
        }
        let mcpDiscovery = await discoverMCPForRoute(route, sessionID: sendSessionID)
        // Plan item 9: the point-context budget uses the model's FULL context
        // window (effective limit from the catalog/overrides). The compiler
        // then fits system+evidence+request inside it.
        let fullWindowTokens = ContextBudgetLogic.effectiveContextLimit(
            modelID: capturedModelID,
            providerID: prepared.capturedRoute.providerID.isEmpty ? nil : prepared.capturedRoute.providerID,
            serverProviders: appState.serverProviders
        )
        let legacyInstruction = directSendInstruction(prepared: prepared, message: text, localPlan: localPlan,
            fullWindowTokens: fullWindowTokens, mcpTools: mcpDiscovery.tools, mcpUnavailable: mcpDiscovery.unavailable,
            capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn(mcpDiscovery.bindings))
        let initialPlain = retryCount == 0 && retryPlan == nil && retryTurn == nil
            && existingUserMessageID == nil && queuedAdmission == nil && queuedSince == nil
            && files.isEmpty && images.isEmpty
        let pointGuidance = makePointTaskGuidancePreflight(prepared: prepared, prompt: text,
            instruction: legacyInstruction, initialPlainComposer: initialPlain, capturedDate: Date(), timeZone: .current)
        let routedGuidance = makeRoutedGuidedInstruction(routedAdmission, prepared: prepared, existing: legacyInstruction)
        let instruction = pointGuidance?.instruction ?? routedGuidance?.instruction ?? legacyInstruction
        let sysPrompt = instruction.text
        await announceContract(instruction.contract, sessionID: sendSessionID ?? turnSessionID)
        // Prior turns were captured before the project scan; do not recompute.
        await MainActor.run {
            appState.setContextStage(
                ContextStageLogLogic.line(for: .files),
                sessionID: sendSessionID
            )
        }
        // Capture compiler inputs once for the actual stage log.
        let stageLanguage = appState.appLanguage
        let mergedPlan = TurnContextCompiler.merged(ContextQueryPlanner.plan(for: text), with: localPlan?.plan)
        let boundedQuery = PointContextQueryLogic.bounded(message: text, plan: mergedPlan)
        let contextQuery = boundedQuery.searchText
        let indexedFileCount = pointContextRecords.count
        // LSP diagnostics for candidate files; unavailable servers yield an honest skip.
        let lspCandidates = LSPPointContextLogic.candidatePaths(
            records: pointContextRecords,
            query: contextQuery
        )
        let lsp = appState.environment.toolServices.lsp
        let lspFacts = await LSPPointContextLogic.facts(
            candidates: lspCandidates,
            projectRoot: pointContextProjectRoot
        ) { path, root in
            await lsp.diagnosticsSummary(path: path, projectRoot: root)
        }
        let lspSection = LSPPointContextLogic.section(facts: lspFacts)
        let assignment = await directOrchestratorAssignment(prepared: prepared, text: text, plan: localPlan?.plan)
        let compiled = await SendContextPreparationLogic.prepareAsync(
            message: assignment,
            records: pointContextRecords,
            projectPath: pointContextProjectRoot,
            isEnabled: prepared.collectionMode != .normal,
            memories: projectMemories,
            ledger: taskLedger,
            extraWarning: contextWarning,
            localPlan: localPlan,
            board: preparedBoard,
            priorTurns: priorTurnsForContext,
            isPlanMode: agentMode == .plan,
            systemPrompt: sysPrompt,
            hasTaskInstructions: true, toolNames: instruction.contract.names,
            skillsDirectory: nil,
            impact: impactReport,
            graphRead: .owned(database: appState.databaseBridge.db, scope: prepared.ordinaryPredecessorScope),
            runningBackgroundTasks: await appState.environment.toolServices.backgroundCommands.snapshot(sessionID: sendSessionID).filter { !$0.isCompleted },
            onStage: { stage in
                // Compiler runs off-main; hop back per stage (user directive п.2).
                let line = ContextStageLogLogic.line(for: stage)
                let request = ContextActionText.compilerStageRequest(
                    stage, message: text, query: boundedQuery,
                    skillsDirectoryPath: nil, indexedFileCount: indexedFileCount, language: stageLanguage
                )
                DispatchQueue.main.async {
                    if let sendSessionID {
                        appState.environment.console.store.log(sessionID: sendSessionID, "ctx stage: \(line)")
                    }
                    appState.setContextStage(line, sessionID: sendSessionID)
                    appState.startContextAction(
                        key: stage.rawValue,
                        title: ContextAssemblyLogLogic.title(for: stage),
                        request: request,
                        processing: line,
                        sessionID: sendSessionID
                    )
                }
            },
            fullWindowTokens: fullWindowTokens,
            lspSection: lspSection, attachedFiles: files,
            priorAttachedFiles: prepared.priorAttachedFiles, focusFiles: prepared.focusFiles,
            language: pointGuidance?.wireLanguage ?? (routedAdmission == nil ? promptLanguage : .english)
        )
        let ordered: PointMaterialPreparation.Result?
        if prepared.collectionMode != .normal {
            ordered = await PointMaterialPreparation.prepare(compiled, previous: previousPointMaterials(prepared, rawAuthoredText: text))
        } else {
            ordered = nil
        }
        let preparation = ordered?.preparation ?? compiled
        let diagnostics = appState.environment.requestDiagnostics
        if diagnostics.isEnabled() {
            diagnostics.logAgent(
                "[CTX] status=\(preparation.status) pack=\(preparation.pack.map { "\($0.text.utf8.count)B" } ?? "nil") modelText_bytes=\(preparation.modelText.utf8.count)"
            )
        }
        // The eligible guidance path cannot finalize a legacy system report:
        // its final composition binds only after the actual assistant shell.
        let finishReport: @MainActor (TurnDelivery.Instruction, TaskGuidanceCardPlan.Receipt?) -> ContextAssemblyReport? = { actual, receipt in
            appState.finishContextAction(key: ContextAssemblyLogLogic.systemKey,
                result: finalTaskGuidanceJournalSummary(actual, receipt: receipt), status: actual.text.isEmpty ? .warning : .done,
                sessionID: sendSessionID)
            return finishDirectContextAssembly(preparation: preparation, projectRoot: pointContextProjectRoot,
                contextEnabled: prepared.collectionMode != .normal, impact: impactReport,
                impactTimedOut: impactTimedOut, systemPromptBytes: actual.text.utf8.count,
                historyTurnCount: priorTurnsForContext.count, sessionID: sendSessionID)
        }
        let ordinaryGuidance = makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: text,
            preparation: preparation, instruction: instruction,
            initialPlainComposer: initialPlain,
            capturedDate: Date(), timeZone: .current, finishReport: finishReport)
        let contextAssemblyReport = ordinaryGuidance == nil
            ? finishReport(instruction, pointGuidance?.provisional.plan.receipt ?? routedGuidance?.receipt) : nil
        if await abandonCancelledTurnIfNeeded(sendSessionID: sendSessionID) {
            if prepared.capturedRoute.primary != nil {
                await recordDirectTiming(directTimeline, sessionID: sendSessionID, completed: false)
            }
            return
        }
        guard await admitPreparedProjectContinuation(prepared) else { return }
        let guidePreparation: PointGuidePreparation.Result
        switch route {
        case .openAICompatible:
            guidePreparation = preparePointGuide(prepared, prompt: text, base: preparation,
                observation: directContext.recordedCollection, system: sysPrompt, limit: fullWindowTokens,
                include: files.isEmpty && images.isEmpty && retryPlan == nil ? includeGuide : nil,
                records: pointContextRecords)
        default:
            guidePreparation = .init(text: TurnDelivery.withSystem(sysPrompt, modelText: preparation.modelText,
                language: promptLanguage))
        }
        let modelText = guidePreparation.text, guides = guidePreparation.guides
        // Without a pack, the context button must show the reason, not a fallback part.
        guard stillOwnsPointSelection(prepared) else {
            appState.endContextCompilation(sessionID: sendSessionID)
            return
        }
        let contextParts = SendContextPreparationLogic.contextParts(preparation, enrichedText: guides.isEmpty ? nil : modelText)
        // Attach the compiled result to the already-presented user row.
        var pointSnapshot: PointRequestSnapshot?
        if let appendedUserMessageID {
            pointSnapshot = await MainActor.run {
                var saved: PointRequestSnapshot?
                self.messageStore.update(id: appendedUserMessageID, in: sendSessionID) { message in
                    guard stillOwnsPointSelection(prepared) else { return }
                    message.parts = MessagePartsBuilder.displayParts(text: text, images: images) + contextParts
                    message.contextSummary = SendContextPreparationLogic.summary(preparation)
                    message.sendInfo = earlySendInfo
                    // Attach only the already observed fact of this exact row,
                    // still in its captured scene/visit. Historical unknowns remain nil.
                    if let observation = directContext.recordedCollection,
                       let owner = prepared.collectionRecordingOwner, owner.identifies(message),
                       owner.visit == contextCollectionRecordingVisit(sessionID: sendSessionID,
                                                                      projectRoot: capturedProjectRoot) {
                        message.sendInfo?.recordedContextCollection = observation
                        if let ordered, let sendSessionID {
                            message.sendInfo?.pointRequest = PointRequestSnapshot(
                                requestID: messageID, userID: appendedUserMessageID, assistantID: assistantID,
                                mode: prepared.collectionMode, recordedAt: observation.observedAt,
                                sessionID: sendSessionID, projectRoot: capturedProjectRoot, prompt: message.content,
                                materials: ordered.materials, sources: preparation.pack?.ledgerSummary == nil
                                    ? [] : directContext.pointSources,
                                omitted: preparation.pack?.manifest.dropped.count ?? 0,
                                references: PointMaterialPreparation.references(pack: preparation.pack,
                                    candidates: projectMemories, goal: taskLedger?.goal), guides: guides)
                            saved = message.sendInfo?.pointRequest
                        }
                    }
                }
                return saved
            }
        }
        // Keep this exact current UI-only notice out of ordinary prior history.
        let currentNotice = retryPlan == nil ? preparation.warning.map(TurnNoticeBuilder.warningNotice) : nil
        let parts = MessagePartsBuilder.build(text: modelText, files: files, images: images)
        guard let turn = await MainActor.run(body: { () -> TurnPhaseCenter.Turn? in
            guard !Task.isCancelled, stillOwnsPointSelection(prepared),
                  isSettledOrdinaryPredecessorCurrent(prepared.ordinaryPredecessorScope, sessionID: sendSessionID)
            else {
                reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved)
                return nil
            }
            let center = appState.environment.turnPhases
            if let existing = center.turn(for: sendSessionID), center.isOrdinaryTerminalReserved(existing) {
                // Do not supersede an already finalizing ordinary turn even
                // if a non-composer callback bypassed the normal message queue.
                return nil
            }
            // Keep the row for a busy retry, but invalidate all callbacks
            // registered by the failed attempt before resuming it.
            if let retryPlan {
                guard let owner = LegacyServeRetryOwner.current,
                      owner.admits(retryPlan, panel: self, agentModeOverride: agentModeOverride),
                      let retryTurn, retryTurn.assistantID == assistantID, retryTurn.sessionID == sendSessionID,
                      center.isActive(retryTurn),
                      case .retrying = center.phase(for: sendSessionID) else { return nil }
            }
            if let currentNotice { messageStore.append(currentNotice, to: sendSessionID) }
            let observation = RecordedLocalPreparationCapture.capture(retryCount: retryCount, retryPlan: retryPlan,
                retryTurn: retryTurn, phases: center, sessionID: sendSessionID, assistantID: assistantID, messageID: messageID)
            let awaitingDispatch = prepared.capturedRoute.primary != nil && prepared.capturedRoutingMode != .perRole
            let turn = beginPreparedServeGeneration(prepared, awaitingDispatch: awaitingDispatch,
                retryTurn: retryTimeline == nil ? nil : retryTurn, retryPlan: retryPlan)
            beginAssistantMessage(turn: turn, retry: retryPlan != nil,
                phase: center.phase(for: sendSessionID) ?? .preparing,
                contextAssemblyReport: contextAssemblyReport,
                recordedPreparation: observation?.observe(turn: turn, phases: center))
            if retryPlan == nil { prepared.serveOrchestratorIntake?.bindFirst(view: self, turn: turn) }
            appState.isLoading = true
            streamingText = ""
            return turn
        }) else {
            if prepared.capturedRoute.primary != nil {
                await recordDirectTiming(directTimeline, sessionID: sendSessionID, completed: false)
            }
            return
        }
        guard isSettledOrdinaryPredecessorCurrent(prepared.ordinaryPredecessorScope, sessionID: sendSessionID) else {
            failUnsettledOrdinaryDispatch(turn)
            return
        }
        let pointDispatch = pointGuidance?.bindCompilation(preparation: preparation, snapshot: pointSnapshot,
            rawPrompt: text, assignment: assignment, modelText: modelText, parts: contextParts, knownNotice: currentNotice,
            report: contextAssemblyReport, panel: self, turn: turn)
        if pointGuidance != nil, pointDispatch == nil {
            retireUnsentPointGuidance(turn)
            return
        }
        let editorialDispatch = bindEditorialDispatch(guidePreparation, prepared: prepared, snapshot: pointSnapshot, rawPrompt: text,
            preparation: preparation, parts: contextParts, knownNotice: currentNotice, report: contextAssemblyReport, turn: turn)
        guard guidePreparation.editorial == nil || editorialDispatch != nil else {
            retireUnsentPointGuidance(turn, input: pointDispatch)
            return
        }
        if retryPlan != nil, LegacyServeRetryOwner.current?.selectionCurrent(self,
                agentModeOverride: agentModeOverride) != true {
            retireLegacyBusyOwner(turn)
            return
        }
        // M1: per-role routing executes the whole role graph locally. It runs
        // BEFORE the route guard: a routed send never uses the composer's
        // nominal provider branch, and each node fails honestly on its own.
        if (prepared.capturedRoutingMode != .perRole || prepared.capturedRoutedRoleRoutes == nil) && appState.modelRoutingConfiguration.mode != prepared.capturedRoutingMode {
            rejectChangedDirectRoute(for: turn)
            return
        }
        if prepared.capturedRoutingMode == .perRole {
            guard routedAdmission?.current(panel: self) != false else { return failUnsettledOrdinaryDispatch(turn) }
            if prepared.projectContinuationHandoff != nil {
                failProjectContinuationDispatch(turn)
                return
            }
            await MainActor.run { self.observeUserTurnTiming(directTimeline, for: turn) }
            directTimeline.beginRoutedWork()
            // 2026-12-13: readers read the project, writers keep files and commands.
            await runPreparedPerRoleTurn(prepared, instruction: instruction, preparation: preparation,
                request: routedAdmission != nil ? preparation.modelText : TurnDelivery.withSystem(sysPrompt, modelText: preparation.modelText, language: promptLanguage),
                files: files, images: images, turn: turn, roleGuidance: routedGuidance?.roleGuidance,
                guidanceOwner: routedAdmission?.dispatchOwner(state: appState))
            return
        }
        // Route was resolved before the first append, so every branch uses
        // the same stable local/remote session identity.
        // Round 8 P3: a `.none` route must never fall through into the serve
        // branch. Surface the reason and stop instead of a silent no-op.
        if let routeError = SendRouteGuard.errorMessage(for: route, serverConnected: appState.serverConnected) {
            await MainActor.run {
                guard appState.endGeneration(turn, phase: .failed(reason: routeError)) else { return }
                appState.isLoading = false
                sseClient.disconnect()
                messageStore.update(id: assistantID) { msg in
                    msg.content = routeError
                    msg.isFinished = true
                    msg.setStreaming(false)
                }
                currentAssistantMessageID = nil
            }
            return
        }
        do {
            // ── Local / custom OpenAI-compatible branch ──────────
            if let primary = prepared.capturedRoute.primary {
                await runOpenAICompatibleDirectTurn(
                    primary: primary,
                    assistantID: assistantID,
                    sendSessionID: sendSessionID,
                    turn: turn,
                    modelText: modelText,
                    files: files,
                    images: images,
                    preparation: preparation,
                    instruction: instruction,
                    agentMode: agentMode,
                    isProjectlessTurn: prepared.capturedProjectRoot.isEmpty,
                    historyAdmission: prepared.directHistoryAdmission(rawText: text, warning: currentNotice),
                    userTimeline: directTimeline,
                    projectContinuationHandoff: prepared.projectContinuationHandoff,
                    projectContinuationNotice: currentNotice,
                    ordinaryPredecessorScope: prepared.ordinaryPredecessorScope,
                    ordinaryGuidance: ordinaryGuidance, capturedToolRoot: capturedToolRoot,
                    pointGuidance: pointDispatch, editorialDispatch: editorialDispatch,
                    editLaunch: initialPlain && prepared.collectionMode == .orchestrator
                        && prepared.capturedRoutingMode == .single ? composerLaunch : nil,
                    capturedBrowserTab: prepared.capturedBrowserTab
                )
                // Stop or supersession before dispatch leaves preparation open.
                // A normal or handled failure already consumed its receipt.
                await recordDirectTiming(directTimeline, sessionID: sendSessionID, completed: false)
                return
            }
            if try await runACPDirectTurn(
                prepared: prepared, turn: turn, modelText: modelText,
                files: files, images: images, text: text, userTimeline: directTimeline
            ) {
                return
            }

            // ── Standard MiMo Serve branch ───────────────────────
            guard route == .mimoServe, let source = prepared.legacyServeSource,
                  let storedOwner = prepared.legacyServeStoredOwner,
                  let sessionID = turn.sessionID, sessionID == sendSessionID else {
                if retryPlan != nil {
                    retireLegacyBusyOwner(turn)
                    return
                }
                throw DirectRouteInvalidated()
            }
            let authorize = legacyServePhysicalAuthorization(source: source, turn: turn, storedOwner: storedOwner)
            let serverTurn = SessionModelTurn(sessionID: sessionID, options: sendOptions,
                client: source.client, parameters: source.parameters,
                authorizeDispatch: authorize, recordRequestTrace: { diagnostics.record($0) })
            guard await prepareLegacyServePhysicalAttempt(source: source, turn: turn, timeline: directTimeline,
                requiresRetryOwner: retryPlan != nil, agentModeOverride: agentModeOverride,
                serverTurn: serverTurn, authorize: authorize) else {
                if retryPlan != nil {
                    retireLegacyBusyOwner(turn)
                    return
                }
                throw DirectRouteInvalidated()
            }
            directTimeline.beginServerWait()
            var responseMessages = try await serverTurn.start(parts: parts)
            try authorize()
            appState.scheduleGitRefresh(sessionID: sessionID)

            if let firstText = SessionModelTurn.loopInput(from: responseMessages) {
                try authorize()
                // Тот же движок хода, что у прямого пути (книга, п. 2.2): сервер
                // помнит историю, результаты уходят одним сообщением сессии.
                let send = serverTurn.replyTransport(console: appState.environment.console)
                let loopResult = try await runSessionToolLoop(
                    firstText: firstText, sessionID: sessionID, assistantID: assistantID, turn: turn,
                    projectRoot: capturedToolRoot, isProjectless: prepared.capturedProjectRoot.isEmpty,
                    agentMode: agentMode, capturedBrowserTab: prepared.capturedBrowserTab,
                    serveOrchestrator: prepared.serveOrchestratorIntake, capturedInstruction: instruction,
                    capturedModelID: capturedModelID, capturedContextMode: prepared.collectionMode,
                    storedOwner: storedOwner, authorize: authorize, userTimeline: directTimeline, send: send
                )
                try authorize()
                directTimeline.beginDelivery()
                let loopSummary = "limit=\(loopResult.iterationLimitReached) final=\(loopResult.finalText.count) chars"
                await appState.environment.console.record(sessionID, "loop done \(loopSummary)")
                if loopResult.finalText != firstText || loopResult.iterationLimitReached {
                    let info = MimoMessageInfo(
                        id: nil, role: "assistant", agent: nil,
                        modelID: nil, providerID: nil, variant: nil, model: nil
                    )
                    responseMessages = [MimoMessageResponse(info: info, parts: [.text(loopResult.finalText)])]
                }
            }

            let firstResponse = SessionSendLogic.assistantResponse(from: responseMessages)
            let reasoningText = firstResponse?.parts?.compactMap { part -> String? in
                if case .reasoning(let value) = part { return value }
                return nil
            }.joined(separator: "\n") ?? ""
            let hasToolActivity = firstResponse?.parts?.contains { part in
                if case .toolInvocation = part { return true }
                return false
            } ?? false
            if ServeResponseFeedbackLogic.failureMessage(
                responseCount: responseMessages.count,
                text: firstResponse?.textContent,
                reasoning: reasoningText,
                hasToolActivity: hasToolActivity
            ) != nil {
                throw MimoServeError.emptyResponse
            }

            try await MainActor.run {
                try authorize()
                let phases = appState.environment.turnPhases
                let hasPendingQuestion = self.appState.pendingQuestionRequest?.sessionID == sessionID
                let mergedParts = messageStore.message(id: assistantID)?.parts ?? []
                let waitingForQuestion = hasPendingQuestion || PlanQuestionLogic.hasPendingQuestions(in: mergedParts)

                if SessionSendLogic.shouldAwaitSSE(
                    responseMessages: responseMessages,
                    hasPendingQuestion: waitingForQuestion
                ) {
                    directTimeline.beginServerWait()
                    return
                }

                directTimeline.beginDelivery()
                if !waitingForQuestion, self.currentAssistantMessageID == assistantID {
                    self.sseClient.disconnect()
                }

                if let firstResponse {
                    let ownsBuffer = self.currentAssistantMessageID == assistantID && self.currentAssistantTurn == turn
                    if let merged = self.messageStore.applyServeHTTPResponse(
                        firstResponse, streamingText: ownsBuffer ? self.streamingText : "",
                        waitingForQuestion: waitingForQuestion, for: turn, phases: phases
                    ) {
                        if self.currentAssistantMessageID == assistantID, self.currentAssistantTurn == turn {
                            self.streamingText = merged.content
                        }
                        self.syncExecutionSteps(from: merged.parts, sessionID: sessionID)
                    }
                    guard phases.isActive(turn) else { return }
                }

                if self.currentAssistantMessageID == assistantID { self.appState.isLoading = false }
                let completionAccepted: Bool
                if waitingForQuestion {
                    directTimeline.beginServerWait()
                    phases.move(to: .awaitingApproval(tool: "question"), for: turn)
                    completionAccepted = false
                } else {
                    completionAccepted = self.appState.endGeneration(turn)
                }
                if !waitingForQuestion {
                    if self.currentAssistantMessageID == assistantID {
                        self.streamingText = ""
                        self.currentAssistantMessageID = nil
                    }
                    self.appState.scheduleGitRefresh(sessionID: sendSessionID)
                    // A terminal/status observer may already have started the next
                    // attempt. Announce only a finished receipt still owned by this nonce.
                    if completionAccepted, !Task.isCancelled,
                       turn.sessionID == sessionID, phases.turn(for: sessionID) == turn,
                       let session = self.appState.sessions.first(where: { $0.id == sessionID }) {
                        self.recordCompletion(turn)
                        self.appState.notificationService.taskCompleted(
                            sessionTitle: session.title,
                            sessionID: session.id
                        )
                    }
                }
            }
        } catch {
            let retryTiming: TurnTimeline?
            if case .mimoServe = route {
                retryTiming = directTimeline
            } else {
                retryTiming = nil
            }
            await handleDirectSendError(
                error,
                assistantID: assistantID,
                retryCount: retryCount,
                turn: turn,
                sendSessionID: sendSessionID,
                selectedID: selectedID,
                messageID: messageID,
                text: text,
                files: files,
                images: images,
                agentModeOverride: agentModeOverride,
                route: route,
                userTimeline: retryTiming, legacyServeOwner: prepared.legacyServeSource.flatMap { source in
                    guard let scope = prepared.ordinaryPredecessorScope,
                          let stored = prepared.legacyServeStoredOwner else { return nil }
                    return LegacyServeRetryOwner(source: source, scope: scope, storedOwner: stored, turn: turn,
                        serveOrchestrator: prepared.serveOrchestratorIntake)
                }
            )
        }
    }
}
