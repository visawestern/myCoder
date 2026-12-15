import SwiftUI
import AppKit

extension ChatPanelView {
    package func performDirectSend(
        text: String,
        files: [FileInfo],
        images: [ClipboardImage] = [],
        agentModeOverride: AgentMode? = nil,
        retryCount: Int = 0,
        retryPlan: SessionBusyRetryLogic.RetryPlan? = nil,
        existingUserMessageID: String? = nil,
        sessionID explicitSessionID: String? = nil
    ) async {
        guard let prepared = await prepareDirectSendTurn(
            text: text,
            files: files,
            images: images,
            agentModeOverride: agentModeOverride,
            retryPlan: retryPlan,
            existingUserMessageID: existingUserMessageID,
            explicitSessionID: explicitSessionID
        ) else { return }
        let assistantID = prepared.assistantID
        let selectedID = prepared.selectedID
        let messageID = prepared.messageID
        let agentMode = prepared.agentMode
        let sendOptions = prepared.sendOptions
        let localProviders = prepared.localProviders
        let route = prepared.route
        let turnSessionID = prepared.turnSessionID
        let capturedProjectRoot = prepared.capturedProjectRoot
        let capturedToolRoot = prepared.capturedToolRoot
        let capturedModelID = prepared.capturedModelID
        let capturedParameters = prepared.capturedParameters
        let priorTurnsForContext = prepared.priorTurnsForContext
        let earlyPreparedSessionID = prepared.earlyPreparedSessionID
        let sendSessionID = prepared.sendSessionID
        let appendedUserMessageID = prepared.appendedUserMessageID
        let earlySendInfo = prepared.earlySendInfo
        // The point context replaces the old auto-search block: the compiler
        // ranks the index, cites real lines and reports what it could not get.
        // It runs before the session is prepared, so a failure can degrade to
        // the raw message instead of blocking the send.
        let pointContextProjectRoot = capturedProjectRoot
        // A chat without a project has no project context to collect. Running
        // the collector with an empty root used to fire "Не удалось собрать
        // точечный контекст / Состояние задачи не сохранено" on every send in
        // "Без проекта". There is nothing to warn about: the send is complete
        // without project evidence.
        let hasProjectForContext = !pointContextProjectRoot.isEmpty
        // Do not scan the project or flash the loader when the feature is off.
        let directContext = await collectDirectSendContext(
            projectRoot: pointContextProjectRoot,
            hasProject: hasProjectForContext,
            needsContextPrep: true,
            sendSessionID: sendSessionID, turnSessionID: turnSessionID,
            agentMode: agentMode, priorTurnsForContext: priorTurnsForContext,
            text: text, focusFiles: prepared.focusFiles
        )
        if await abandonCancelledTurnIfNeeded(sendSessionID: sendSessionID) { return }
        let pointContextRecords = directContext.pointContextRecords
        let projectMemories = directContext.projectMemories
        let taskLedger = directContext.taskLedger
        let contextWarning = directContext.contextWarning
        let localPlan = directContext.localPlan
        let preparedBoard = directContext.preparedBoard
        let impactReport = directContext.impactReport
        let impactTimedOut = directContext.impactTimedOut
        // The system instruction is built BEFORE the context is compiled: the
        // pack carries it, so the context viewer can show the whole payload
        // (system + point context + request) instead of only the evidence half.
        // It is still sent as its own system message, never inside the user
        // text, so nothing is duplicated on the wire.
        let turnProjectRoot = capturedToolRoot
        let turnParams = capturedParameters
        let webUserRules: String
        if case .web(let configID) = route {
            webUserRules = WebProviderStore.load().first(where: { $0.id == configID })?.systemPrompt ?? ""
        } else { webUserRules = "" }
        await MainActor.run {
            appState.startContextAction(
                key: ContextAssemblyLogLogic.systemKey,
                title: "Системная инструкция",
                request: "Модель: \(capturedModelID); проект: \(capturedProjectRoot.isEmpty ? "не открыт" : capturedProjectRoot); режим: \(agentMode.rawValue)",
                processing: "Собираю правила проекта, режим работы и правила провайдера",
                sessionID: sendSessionID
            )
        }
        // Harness выбирается под этот запрос: текст + план внутренней модели
        // (он готов выше) + предыдущий запрос чата для «продолжай».
        let instruction = ChatPanelView.turnInstruction(
            route: route,
            userRules: [webUserRules, turnParams.systemPrompt ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n"),
            toolRoot: turnProjectRoot,
            isProject: !capturedProjectRoot.isEmpty,
            agentMode: agentMode,
            message: text,
            localPlan: localPlan,
            priorTurns: priorTurnsForContext,
            isGoalTurn: appState.sessionGoal(forSession: sendSessionID) != nil
        )
        let sysPrompt = instruction.text
        await MainActor.run {
            appState.finishContextAction(
                key: ContextAssemblyLogLogic.systemKey,
                result: TurnDelivery.journalSummary(instruction),
                status: sysPrompt.isEmpty ? .warning : .done,
                sessionID: sendSessionID
            )
        }
        // Prior turns already computed above (before any potentially heavy
        // project scan) — do not recompute.
        await MainActor.run {
            appState.setContextStage(
                ContextStageLogLogic.line(for: .files),
                sessionID: sendSessionID
            )
        }
        // What the compiler is about to look at — captured once so the log can
        // name the real inputs of every stage.
        let skillsDirectory = MyCoderPaths.skillsDir(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        let mergedPlan = TurnContextCompiler.merged(ContextQueryPlanner.plan(for: text), with: localPlan?.plan)
        let boundedQuery = PointContextQueryLogic.bounded(message: text, plan: mergedPlan)
        let contextQuery = boundedQuery.searchText
        let indexedFileCount = pointContextRecords.count
        // Plan item 9: the point-context budget uses the model's FULL context
        // window (effective limit from the catalog/overrides). The compiler
        // then fits system+evidence+request inside it.
        let fullWindowTokens = ContextBudgetLogic.effectiveContextLimit(
            modelID: capturedModelID,
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            serverProviders: appState.serverProviders
        )
        // Plan item 10: LSP-assisted point context — probe diagnostics for the
        // most relevant candidate files; unavailable servers simply yield no
        // section (honest skip), never fabricated data.
        let lspCandidates = LSPPointContextLogic.candidatePaths(
            records: pointContextRecords,
            query: contextQuery
        )
        let lspFacts = await LSPPointContextLogic.facts(
            candidates: lspCandidates,
            projectRoot: pointContextProjectRoot
        )
        let lspSection = LSPPointContextLogic.section(facts: lspFacts)
        let preparation = await SendContextPreparationLogic.prepareAsync(
            message: text,
            records: pointContextRecords,
            projectPath: pointContextProjectRoot,
            isEnabled: appState.isPointContextEnabled,
            memories: projectMemories,
            ledger: taskLedger,
            extraWarning: contextWarning,
            localPlan: localPlan,
            board: preparedBoard,
            priorTurns: priorTurnsForContext,
            isPlanMode: agentMode == .plan,
            systemPrompt: sysPrompt,
            skillsDirectory: skillsDirectory,
            impact: impactReport,
            runningBackgroundTasks: await BackgroundCommandCenter.shared.snapshot(sessionID: sendSessionID).filter { !$0.isCompleted },
            onStage: { stage in
                // Compiler runs off-main; hop back per stage (user directive п.2).
                let line = ContextStageLogLogic.line(for: stage)
                let request: String
                switch stage {
                case .skills:
                    request = "Каталог скиллов: \(skillsDirectory.path)\n\(PointContextQueryLogic.evidenceRequestSummary(boundedQuery))"
                case .graph:
                    request = PointContextQueryLogic.graphRequestSummary(boundedQuery, indexedFileCount: indexedFileCount)
                case .files:
                    request = "Бюджет: \(TurnContextCompiler.defaultBudgetTokens) токенов · кандидатов до \(TurnContextCompiler.defaultMaxFiles)\n\(PointContextQueryLogic.evidenceRequestSummary(boundedQuery))"
                case .impact:
                    request = PointContextQueryLogic.requestSummary(for: text)
                default:
                    request = ""
                }
                DispatchQueue.main.async {
                    if let sendSessionID { GenerationLogStore.shared.log(sessionID: sendSessionID, "ctx stage: \(line)") }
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
            priorAttachedFiles: prepared.priorAttachedFiles, focusFiles: prepared.focusFiles
        )
        if StreamDiagnostics.isEnabled {
            StreamDiagnostics.log(
                "[CTX] status=\(preparation.status) pack=\(preparation.pack.map { "\($0.text.utf8.count)B" } ?? "nil") modelText_bytes=\(preparation.modelText.utf8.count)",
                file: "/tmp/mycoder_agent.log"
            )
        }
        let contextAssemblyReport: ContextAssemblyReport? = await MainActor.run {
            appState.setContextStage(
                ContextStageLogLogic.doneLine(
                    fileCount: preparation.pack?.manifest.included.count ?? 0,
                    memoryCount: preparation.pack?.memoryIDs.count ?? 0,
                    hasGraph: preparation.pack?.sections.contains { $0.title == "Граф кода" } ?? false,
                    hasImpact: preparation.pack?.sections.contains { $0.title.contains("зависимостях") } ?? false
                ),
                sessionID: sendSessionID
            )
            // Close the journal: every action now has its real outcome, and
            // the skipped ones say why they were skipped.
            let finalizedLog = appState.completeContextAssembly(ContextAssemblyLogLogic.Facts(
                preparation: preparation,
                projectRoot: pointContextProjectRoot,
                contextEnabled: appState.isPointContextEnabled,
                plannerEnabled: appState.isLocalQueryPlannerEnabled,
                impact: impactReport,
                impactTimedOut: impactTimedOut,
                systemPromptBytes: sysPrompt.utf8.count,
                historyTurnCount: priorTurnsForContext.count
            ), sessionID: sendSessionID)
            appState.endContextCompilation(sessionID: sendSessionID)
            return finalizedLog.hasEntries
                ? ContextAssemblyLogLogic.report(from: finalizedLog)
                : nil
        }
        if await abandonCancelledTurnIfNeeded(sendSessionID: sendSessionID) { return }
        let modelText: String
        switch route {
        case .openAICompatible, .web:
            modelText = preparation.modelText
        default:
            modelText = TurnDelivery.withSystem(sysPrompt, modelText: preparation.modelText)
        }
        // Когда пакета нет, `contextParts` пуст — тогда в `MessageRowView`
        // срабатывает `contextSummaryButton` с честной причиной, а не
        // запасной фолбэк-часть (которая навсегда прятала причину).
        let contextParts = SendContextPreparationLogic.contextParts(preparation)
        // Сообщение уже показано заранее; теперь прикрепляем результат
        // сборки контекста к нему.
        if let appendedUserMessageID {
            await MainActor.run {
                self.messageStore.update(id: appendedUserMessageID) { message in
                    message.parts = MessagePartsBuilder.displayParts(text: text, images: images) + contextParts
                    message.contextSummary = SendContextPreparationLogic.summary(preparation)
                    message.sendInfo = earlySendInfo
                }
            }
        }
        // Everything below writes to this session, even if the user opened
        // another chat while the context was being prepared.
        if retryPlan == nil, let warning = preparation.warning {
            await MainActor.run {
                // Visible degradation: the send goes ahead with the raw
                // message, and the user is told why no context was added.
                // A notice is UI status, not dialogue: `.system` keeps it out
                // of the model history window (it used to push real answers out).
                messageStore.append(TurnNoticeBuilder.warningNotice(warning), to: sendSessionID)
            }
        }
        let parts = MessagePartsBuilder.build(text: modelText, files: files, images: images)
        await MainActor.run {
            currentAssistantMessageID = assistantID
            if retryPlan == nil {
                var initialParts: [MessagePartContent] = []
                if let contextAssemblyReport {
                    initialParts.append(.contextAssembly(contextAssemblyReport))
                }
                messageStore.append(
                    Message(id: assistantID, role: .assistant, content: "",
                            isStreaming: true, parts: initialParts),
                    to: sendSessionID
                )
            } else {
                messageStore.update(id: assistantID) { message in
                    message.content = ""
                    message.isFinished = false
                    message.isStreaming = true
                    if let contextAssemblyReport {
                        MessageResponseMergeLogic.upsertContextAssemblyPart(
                            &message.parts,
                            report: contextAssemblyReport
                        )
                    }
                }
            }
            appState.isLoading = true

            appState.isStreaming = true
            streamingText = ""
        }

        // M1: per-role routing executes the whole role graph locally. It runs
        // BEFORE the route guard: a routed send never uses the composer's
        // nominal provider branch, and each node fails honestly on its own.
        if appState.modelRoutingConfiguration.mode == .perRole {
            // 2026-12-13: readers read the project, writers keep files and commands.
            await runPerRoleTurn(RoutedToolTurnInput(
                assistantID: assistantID, sendSessionID: sendSessionID,
                request: TurnDelivery.withSystem(sysPrompt, modelText: preparation.modelText),
                modelText: preparation.modelText, files: files, images: images,
                preparation: preparation, sysPrompt: sysPrompt, agentMode: agentMode,
                isProjectlessTurn: prepared.capturedProjectRoot.isEmpty
            ))
            return
        }

        // Route was resolved before the first append, so every branch uses
        // the same stable local/remote session identity.
        // Round 8 P3: a `.none` route must never fall through into the serve
        // branch. Surface the reason and stop instead of a silent no-op.
        if let routeError = SendRouteGuard.errorMessage(for: route, serverConnected: appState.serverConnected) {
            await MainActor.run {
                appState.isLoading = false
                appState.isStreaming = false
                sseClient.disconnect()
                messageStore.update(id: assistantID) { msg in
                    msg.content = routeError
                    msg.isFinished = true
                    msg.isStreaming = false
                }
                currentAssistantMessageID = nil
            }
            return
        }

        do {
            // ── Local `opencode serve` branch (OC-3) ──────────
            // The user's own authenticated server: session REST API with
            // basic auth, NOT OpenAI /v1. Serve sessions persist server-side;
            // reuse ours per chat so follow-ups keep context.
            if case .openCodeServe(let baseURL, let headers, let providerID, let model) = route {
                try await runOpenCodeServeDirectTurn(
                    baseURL: baseURL,
                    headers: headers,
                    providerID: providerID,
                    model: model,
                    assistantID: assistantID,
                    earlyPreparedSessionID: earlyPreparedSessionID,
                    modelText: modelText
                )
                return
            }

            // ── Local / custom OpenAI-compatible branch ──────────
            if case .openAICompatible(let baseURL, let apiKey, let model) = route {
                await runOpenAICompatibleDirectTurn(
                    baseURL: baseURL,
                    apiKey: apiKey,
                    model: model,
                    assistantID: assistantID,
                    sendSessionID: sendSessionID,
                    modelText: modelText,
                    files: files,
                    images: images,
                    preparation: preparation,
                    sysPrompt: sysPrompt,
                    agentMode: agentMode,
                    isProjectlessTurn: prepared.capturedProjectRoot.isEmpty
                )
                return
            }

            // ── Web-chat provider branch (browser tool-emulation) ─
            if case .web(let configID) = route {
                guard let cfg = WebProviderStore.load().first(where: { $0.id == configID }) else {
                    // Round 8 R2: the web config was deleted after selection —
                    // surface it instead of falling through into the serve branch.
                    let missing = SendRouteGuard.webConfigMissingMessage(configID: configID)
                    await MainActor.run {
                        self.appState.isLoading = false
                        self.appState.isStreaming = false
                        self.messageStore.update(id: assistantID) { msg in
                            msg.content = missing ?? "The web provider is no longer configured."
                            msg.isFinished = true
                            msg.isStreaming = false
                        }
                        self.currentAssistantMessageID = nil
                    }
                    return
                }
                let chatID = sendSessionID ?? assistantID
                activeWebChatID = chatID
                await runWebChatTurn(config: cfg, text: modelText, assistantID: assistantID, chatID: chatID, preparedSystemPrompt: sysPrompt)
                return
            }

            if try await runACPDirectTurn(
                route: route,
                localProviders: localProviders,
                assistantID: assistantID,
                modelText: modelText,
                files: files,
                images: images,
                agentModeOverride: agentModeOverride,
                text: text
            ) {
                return
            }

            // ── Standard MiMo Serve branch ───────────────────────
            await MainActor.run {
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = SendStatusText.thinkingPlaceholder(modelID: self.appState.effectiveSelectedModel())
                }
            }
            guard let sessionID = sendSessionID
                    ?? messageStore.currentSessionID
                    ?? appState.selectedSession?.id
                    ?? selectedID else {
                throw MimoServeError.httpError(statusCode: 0)
            }
            await GenerationLogStore.record(sessionID, "send start model=\(appState.effectiveSelectedModel())")

            // Do not re-pin the visible chat: the user may have opened another
            // one while this turn was being prepared.
            
            await MainActor.run {
                sseClient.onEvent = { type, payload in
                    Task { @MainActor in
                        self.handleSSEEvent(type: type, payload: payload)
                    }
                }
            }
            
            if let url = URL(string: "http://127.0.0.1:\(appState.serverPort)/global/event") {
                sseClient.connect(url: url)
            }
            
            var responseMessages = try await appState.mimoClient.sendMessage(
                sessionID: sessionID,
                parts: parts,
                options: sendOptions,
                parameters: ModelCallParametersStore.parameters(for: appState.effectiveSelectedModel())
            )
            appState.scheduleGitRefresh(sessionID: sessionID)

            // Локальный агентский цикл для текстовых протоколов вызовов
            // (DSML / ```tool / Anthropic function_calls и т.п.): если сервер
            // вернул текст с вызовами без структурированных tool-инвокаций,
            // выполняем их ПОСЛЕДОВАТЕЛЬНО и отправляем результаты одним
            // ответом обратно модели.
            if let firstResponse = SessionSendLogic.assistantResponse(from: responseMessages),
               !(firstResponse.parts?.contains { part in
                   if case .toolInvocation = part { return true }
                   return false
               } ?? false) {
                var timelineParts: [MessagePartContent] = []
                var loopExecutor = ProjectWebToolExecutor.bridged(
                    projectRoot: capturedToolRoot,
                    accessLevel: appState.effectiveAccessLevel,
                    sessionId: sessionID,
                    messageId: assistantID,
                    isProjectless: prepared.capturedProjectRoot.isEmpty,
                    planWorkspaceRedirect: agentMode == .plan
                )
                loopExecutor.projectlessWritePrompt = { suggested in
                    guard let created = await self.promptCreateProjectForFileWrite(
                        suggestedName: suggested,
                        sessionID: sessionID
                    ) else { return nil }
                    // Тот же чат апгрейднут до проекта: цикл продолжает работу
                    // с новой рабочей папкой, а не с мертвым корнем.
                    loopExecutor.projectRoot = created
                    loopExecutor.isProjectless = false
                    return created
                }
                let loopResult = await AgentToolLoopLogic.run(
                    initialText: firstResponse.textContent,
                    execute: { call in
                        await GenerationLogStore.record(sessionID, "loop tool start \(call.name)")
                        // Интерактивный вопрос (ordinary API-провайдер):
                        // карточка выбора в чате, затем продолжение цикла.
                        if let questionResult = await InteractiveQuestionRouter.routeIfQuestion(
                            call: call,
                            sessionID: sessionID,
                            present: { pending in
                                self.presentLocalQuestion(pending)
                            }
                        ) {
                            return questionResult
                        }
                        let result = await executeWithDestructiveApproval(call, executor: loopExecutor, assistantID: assistantID)
                        await self.syncTodoAfterTool(call, executor: loopExecutor, sessionID: sessionID)
                        return result
                    },
                    emitToolCall: { call, result in
                        await GenerationLogStore.record(sessionID, "loop tool \(call.name) result \(result.count) chars")
                        let argsText = call.arguments
                            .map { "\($0.key)=\($0.value)" }
                            .joined(separator: ", ")
                        timelineParts.append(.toolCall(
                            name: call.name, args: argsText,
                            result: result, callID: UUID().uuidString
                        ))
                        await MainActor.run {
                            self.publishToolParts(
                                AssistantTurnPartsLogic.directTimelineParts(
                                    timeline: timelineParts, answer: ""
                                ),
                                assistantID: assistantID
                            )
                        }
                    },
                    sendBack: { block in
                        await GenerationLogStore.record(sessionID, "loop sendBack \(block.count) chars")
                        let msgs = try await appState.mimoClient.sendMessage(
                            sessionID: sessionID,
                            parts: [["type": "text", "text": block]],
                            options: sendOptions,
                            parameters: ModelCallParametersStore.parameters(for: appState.effectiveSelectedModel())
                        )
                        return SessionSendLogic.assistantResponse(from: msgs)?.textContent ?? ""
                    }
                )
                let loopSummary = "limit=\(loopResult.iterationLimitReached) final=\(loopResult.finalText.count) chars"
                await GenerationLogStore.record(sessionID, "loop done \(loopSummary)")
                if loopResult.finalText != firstResponse.textContent || loopResult.iterationLimitReached {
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

            await MainActor.run {
                let hasPendingQuestion = self.appState.pendingQuestionRequest?.sessionID == sessionID
                let mergedParts = messageStore.message(id: self.currentAssistantMessageID ?? "")?.parts ?? []
                let waitingForQuestion = hasPendingQuestion || PlanQuestionLogic.hasPendingQuestions(in: mergedParts)

                if SessionSendLogic.shouldAwaitSSE(
                    responseMessages: responseMessages,
                    hasPendingQuestion: waitingForQuestion
                ) {
                    return
                }

                if !waitingForQuestion {
                    self.sseClient.disconnect()
                }

                if let firstResponse {
                    let merged = MessageResponseMergeLogic.mergedAssistantMessage(
                        existing: messageStore.message(id: self.currentAssistantMessageID ?? "") ?? Message(role: .assistant, content: ""),
                        serverParts: firstResponse.parts,
                        serverText: firstResponse.textContent,
                        streamingText: self.streamingText
                    )
                    self.streamingText = merged.content
                    self.messageStore.update(id: self.currentAssistantMessageID ?? "") { msg in
                        msg.content = merged.content
                        msg.reasoning = merged.reasoning
                        msg.parts = MessageResponseMergeLogic.preservingContextAssemblyParts(
                            from: msg.parts,
                            into: merged.parts
                        )
                        msg.isFinished = !waitingForQuestion
                        msg.isStreaming = waitingForQuestion
                    }
                    self.syncExecutionSteps(from: merged.parts, sessionID: sessionID)
                }

                self.appState.isLoading = false
                self.appState.isStreaming = false
                if !waitingForQuestion {
                    self.streamingText = ""
                    self.currentAssistantMessageID = nil
                    self.appState.scheduleGitRefresh(sessionID: sendSessionID)
                    // Notify: task complete. The turn belongs to its own chat,
                    // which may not be the one currently on screen.
                    if let session = self.appState.sessions.first(where: { $0.id == sessionID }) {
                        self.appState.notificationService.taskCompleted(
                            sessionTitle: session.title,
                            sessionID: session.id
                        )
                    }
                }
            }
        } catch {
            await handleDirectSendError(
                error,
                assistantID: assistantID,
                retryCount: retryCount,
                sendSessionID: sendSessionID,
                selectedID: selectedID,
                messageID: messageID,
                text: text,
                files: files,
                images: images,
                agentModeOverride: agentModeOverride,
                route: route
            )
        }
    }
}
