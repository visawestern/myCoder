import Foundation

/// Router turn WITH tools (owner 2026-12-13): the context is assembled once by
/// the send pipeline (system prompt, point context, history) and handed down
/// the chain. Readers (planning, research, review) read the project with
/// read-only tools; writers (execution, correction) run in the chat's normal
/// tool loop, with files, commands, approvals and the access gate.
extension ChatPanelView {

    /// Shared, Sendable facts of one tool turn.
    package struct RoutedToolTurnInput {
        package let assistantID: String
        package let sendSessionID: String?
        package let request: String
        package let modelText: String
        package let files: [FileInfo]
        package let images: [ClipboardImage]
        package let preparation: SendContextPreparation
        package let instruction: TurnDelivery.Instruction
        package let agentMode: AgentMode
        package let isProjectlessTurn: Bool

        package init(assistantID: String, sendSessionID: String? = nil, request: String, modelText: String, files: [FileInfo], images: [ClipboardImage], preparation: SendContextPreparation, instruction: TurnDelivery.Instruction, agentMode: AgentMode, isProjectlessTurn: Bool) {
            self.assistantID = assistantID
            self.sendSessionID = sendSessionID
            self.request = request
            self.modelText = modelText
            self.files = files
            self.images = images
            self.preparation = preparation
            self.instruction = instruction
            self.agentMode = agentMode
            self.isProjectlessTurn = isProjectlessTurn
        }
    }

    /// Runs one per-role send. Chooses the tool turn or the old text-only
    /// chain (with a visible note when the executor cannot use tools).
    ///
    /// Вход: собранный ход (`RoutedToolTurnInput`).
    /// Выход: нет (сообщения, журнал маршрута и состояние чата обновлены).
    /// Что: один раз решает путь, затем роли идут по графу.
    /// Зависимости: `RoutedToolTurnLogic`, `runRoutedTurn`, `buildRoutedTurnSnapshot`.
    package func runPerRoleTurn(_ input: RoutedToolTurnInput) async {
        if let sid = input.sendSessionID ?? messageStore.currentSessionID {
            GenerationLogStore.shared.log(
                sessionID: sid, "routed turn start (per-role tools)")
        }
        let snapshot = await MainActor.run {
            buildRoutedTurnSnapshot(
                sessionID: input.sendSessionID,
                request: input.request,
                agentMode: input.agentMode,
                files: input.files,
                images: input.images
            )
        }
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        let executionKind = resolver.assignment(for: .execution)
            .map { RoleTransportResolver.kind(for: $0, context: snapshot.context) } ?? .unresolved
        let reason = RoutedToolTurnLogic.textOnlyReason(agentMode: input.agentMode, executionKind: executionKind)
        guard RoutedToolTurnLogic.toolsEnabled(snapshot.configuration), reason == nil else {
            await runRoutedTurn(
                assistantID: input.assistantID,
                sendSessionID: input.sendSessionID,
                request: input.request,
                files: input.files,
                images: input.images,
                agentMode: input.agentMode
            )
            if let reason, RoutedToolTurnLogic.toolsEnabled(snapshot.configuration) {
                await MainActor.run {
                    messageStore.append(TurnNoticeBuilder.warningNotice(L.t(reason)), to: input.sendSessionID)
                }
            }
            return
        }
        await runRoutedToolTurn(input, snapshot: snapshot)
    }

    /// Walks the role graph: readers with read-only tools, writers in the chat
    /// tool loop, review → correction cycles, honest journal of every node.
    ///
    /// Вход: ход и снимок маршрута.
    /// Выход: нет (итог в сообщении ассистента; замечания ревью — отдельной
    /// строкой и новым ответом исправления).
    /// Что: контекст собран один раз; план и факты читающих ролей
    /// дописываются исполнителю; ошибка узла останавливает ход честно.
    /// Зависимости: `TurnRouteGraph`, `RoleToolLoop`, `RoleRequestExecutor`,
    /// `runOpenAICompatibleDirectTurn`, `ReviewResponseParser`.
    package func runRoutedToolTurn(_ input: RoutedToolTurnInput, snapshot: RoutedTurnSnapshot) async {
        let graph = TurnRouteGraph.build(
            agentMode: snapshot.agentMode,
            hasImages: !snapshot.images.isEmpty,
            mainSupportsVision: snapshot.mainSupportsVision,
            disabledRoles: snapshot.configuration.disabledRoles
        )
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        do {
            try RoutedTurnLogic.validateAllRoles(
                graph: graph, resolver: resolver,
                availableModels: snapshot.availableModels, visionSupport: snapshot.visionSupport
            )
        } catch {
            await finishRoutedToolTurn(input, messageID: input.assistantID, entries: [], text: error.localizedDescription)
            return
        }
        let context = snapshot.context
        let carriers = RoutedImagesPolicy.imageCarryingRoles(
            roles: graph.initialRoles,
            primary: snapshot.primary,
            assignments: { resolver.assignment(for: $0) },
            visionSupport: { snapshot.visionSupport[$0] },
            transportKind: { RoleTransportResolver.kind(for: $0, context: context) }
        )
        if graph.requiresVisionFallback, !carriers.contains(.vision) {
            await finishRoutedToolTurn(input, messageID: input.assistantID, entries: [], text: ModelRoutingError.visionUnavailable.localizedDescription)
            return
        }
        let projectRoot = await MainActor.run { appState.toolWorkingDirectory(forSession: input.sendSessionID) }
        let execute = RoleToolExecutorFactory.make(projectRoot: projectRoot, sessionID: input.sendSessionID)
        let hasWriter = graph.initialRoles.contains { RoleToolAccess.writes($0) }
        var state = RoutedToolTurnState(assistantID: input.assistantID)

        for role in graph.initialRoles {
            guard !Task.isCancelled else { break }
            let assignment = resolver.assignment(for: role) ?? snapshot.primary
            switch RoutedToolTurnLogic.stage(for: role, graphHasWriter: hasWriter) {
            case .skip:
                continue
            case .reader(let tools):
                let ok = await runReaderRole(
                    role, assignment: assignment, tools: tools, input: input, context: context,
                    images: carriers.contains(role) ? snapshot.images : [], execute: execute, state: &state
                )
                if !ok { return await finishRoutedToolTurn(input, messageID: state.assistantID, entries: state.entries, text: state.failure) }
            case .writer:
                let ok = await runWriterRole(
                    role, assignment: assignment, context: context, input: input,
                    text: RoutedToolTurnLogic.executorText(modelText: input.modelText, artifacts: state.artifacts),
                    state: &state
                )
                if !ok { return await finishRoutedToolTurn(input, messageID: state.assistantID, entries: state.entries, text: nil) }
            case .reviewCycle:
                await runReviewCycles(
                    graph: graph, resolver: resolver, primary: snapshot.primary, context: context,
                    input: input, execute: execute, state: &state
                )
                if let failure = state.failure {
                    // The executor's answer stays; the review error is a notice.
                    await appendRouteNotice(failure, sessionID: input.sendSessionID)
                    return await finishRoutedToolTurn(input, messageID: state.assistantID, entries: state.entries, text: nil)
                }
            }
        }
        let readerAnswer = hasWriter ? nil : (state.artifacts[.finalResponse] ?? state.artifacts[.planning])
        await finishRoutedToolTurn(input, messageID: state.assistantID, entries: state.entries, text: readerAnswer, writerAnswered: hasWriter)
    }

    /// Mutable progress of one tool turn.
    package struct RoutedToolTurnState {
        package var assistantID: String
        package var artifacts: [ModelRole: String] = [:]
        package var entries: [TurnRouteJournalEntry] = []
        package var failure: String?

        package init(assistantID: String, artifacts: [ModelRole: String] = [:], entries: [TurnRouteJournalEntry] = [], failure: String? = nil) {
            self.assistantID = assistantID
            self.artifacts = artifacts
            self.entries = entries
            self.failure = failure
        }
    }

    /// One reading role: one request, or a read-only tool loop.
    ///
    /// Вход: роль, модель, разрешённые инструменты, ход, транспорт, картинки.
    /// Выход: true — роль ответила; false — ошибка (текст в `state.failure`).
    /// Что: запрещённый инструмент не выполняется (`RoleToolLoop`).
    /// Зависимости: `RoleToolLoop`, `RoleRequestExecutor`, `TurnRoutePrompts`.
    package func runReaderRole(_ role: ModelRole,
                       assignment: ModelAssignment,
                       tools: Set<String>,
                       input: RoutedToolTurnInput,
                       context: RoleTransportContext,
                       images: [ClipboardImage],
                       execute: @escaping RoleToolLoop.Execute,
                       progressInMessage: Bool = true,
                       state: inout RoutedToolTurnState) async -> Bool {
        await showRouteProgress(
            role: role, assignment: assignment,
            messageID: progressInMessage ? state.assistantID : nil
        )
        let prompt = TurnRoutePrompts.input(role: role, request: input.request, artifacts: state.artifacts)
        let startedAt = Date()
        let inputs = Array(state.artifacts.keys)
        do {
            let result = try await RoleToolLoop(role: role, allowedTools: tools).run(
                baseInput: prompt,
                send: { text in
                    try await RoleRequestExecutor(context: context)
                        .send(role: role, assignment: assignment, input: text, images: images)
                },
                execute: execute
            )
            state.artifacts[role] = result.text
            state.entries.append(RoutedToolTurnLogic.journalEntry(
                role: role, assignment: assignment, sessionID: input.sendSessionID,
                startedAt: startedAt, inputs: inputs, result: result, error: nil
            ))
            return true
        } catch {
            state.entries.append(RoutedToolTurnLogic.journalEntry(
                role: role, assignment: assignment, sessionID: input.sendSessionID,
                startedAt: startedAt, inputs: inputs, result: nil, error: error.localizedDescription
            ))
            state.failure = error is CancellationError
                ? L.t(AppLocalizationKey.locGenerationStopped)
                : RoutedTurnLogic.failureMessage(entries: state.entries, error: error)
            return false
        }
    }

    /// One writing role in the chat tool loop (files, commands, approvals).
    ///
    /// Вход: роль, модель, транспорт, ход, текст для модели, состояние.
    /// Выход: true — роль отработала; false — ошибка модели или остановка
    /// (сообщение уже показывает это само).
    /// Что: пишет в текущее сообщение ассистента `state.assistantID`.
    /// Зависимости: `runOpenAICompatibleDirectTurn`, `RoutedToolTurnLogic`.
    package func runWriterRole(_ role: ModelRole,
                       assignment: ModelAssignment,
                       context: RoleTransportContext,
                       input: RoutedToolTurnInput,
                       text: String,
                       state: inout RoutedToolTurnState) async -> Bool {
        let kind = RoleTransportResolver.kind(for: assignment, context: context)
        let startedAt = Date()
        guard let target = RoutedToolTurnLogic.writerTarget(for: kind) else {
            state.entries.append(RoutedToolTurnLogic.journalEntry(
                role: role, assignment: assignment, sessionID: input.sendSessionID,
                startedAt: startedAt, inputs: [], result: nil, error: RoutedToolTurnLogic.textOnlyNote
            ))
            await MainActor.run {
                messageStore.update(id: state.assistantID) { msg in
                    msg.content = L.t(RoutedToolTurnLogic.textOnlyNote)
                    msg.isFinished = true
                    msg.setStreaming(false)
                }
            }
            return false
        }
        await runOpenAICompatibleDirectTurn(
            baseURL: target.baseURL, apiKey: target.apiKey, model: target.model,
            assistantID: state.assistantID, sendSessionID: input.sendSessionID,
            modelText: text, files: input.files, images: input.images,
            preparation: input.preparation, instruction: input.instruction,
            agentMode: input.agentMode, isProjectlessTurn: input.isProjectlessTurn
        )
        let answer = await MainActor.run { messageStore.message(id: state.assistantID)?.content ?? "" }
        let failed = RoutedToolTurnLogic.writerFailed(messageText: answer) || Task.isCancelled
        state.artifacts[role] = answer
        state.entries.append(RoutedToolTurnLogic.journalEntry(
            role: role, assignment: assignment, sessionID: input.sendSessionID,
            startedAt: startedAt, inputs: Array(state.artifacts.keys),
            result: failed ? nil : ModelRoleResult(text: answer), error: failed ? answer : nil
        ))
        return !failed
    }

    /// Review → correction cycles. Each correction is a new assistant answer
    /// under a visible notice with the reviewer's findings.
    ///
    /// Вход: граф, резолвер, основная модель, транспорт, ход, исполнитель
    /// инструментов, состояние.
    /// Выход: нет (ошибка ревью — в `state.failure`).
    /// Что: не больше `graph.maxReviewCycles` исправлений; остаток замечаний
    /// показывается честно, без «всё готово».
    /// Зависимости: `runReaderRole`, `runWriterRole`, `ReviewResponseParser`.
    package func runReviewCycles(graph: TurnRouteGraph,
                         resolver: ModelRouteResolver,
                         primary: ModelAssignment,
                         context: RoleTransportContext,
                         input: RoutedToolTurnInput,
                         execute: @escaping RoleToolLoop.Execute,
                         state: inout RoutedToolTurnState) async {
        guard state.artifacts[.execution] != nil else { return }
        let reviewAssignment = resolver.assignment(for: .review) ?? primary
        let correctionAssignment = resolver.assignment(for: .correction) ?? primary
        var cycle = 0
        while !Task.isCancelled {
            let ok = await runReaderRole(
                .review, assignment: reviewAssignment, tools: RoleToolAccess.readTools(for: .review),
                input: input, context: context, images: [], execute: execute,
                progressInMessage: false, state: &state
            )
            guard ok else { return }
            let findings = ReviewResponseParser.issues(from: state.artifacts[.review] ?? "")
            if findings.isEmpty { return }
            guard cycle < graph.maxReviewCycles else {
                await appendRouteNotice(
                    L.t("Review still has findings after the correction limit:") + "\n" + ReviewResponseParser.findingsText(findings),
                    sessionID: input.sendSessionID
                )
                return
            }
            cycle += 1
            await appendRouteNotice(
                L.t("Review found problems, the correction model is fixing them:") + "\n" + ReviewResponseParser.findingsText(findings),
                sessionID: input.sendSessionID
            )
            state.assistantID = await startCorrectionMessage(sessionID: input.sendSessionID)
            let text = RoutedToolTurnLogic.correctionText(
                modelText: input.modelText,
                executionReport: state.artifacts[.correction] ?? state.artifacts[.execution] ?? "",
                findings: findings
            )
            let fixed = await runWriterRole(
                .correction, assignment: correctionAssignment, context: context,
                input: input, text: text, state: &state
            )
            guard fixed else { return }
        }
    }

    /// - Вход: роль, модель, id сообщения (nil — не трогать текст ответа).
    /// - Выход: нет.
    /// - Что: строка «⚙️ роль → провайдер/модель…» в пузыре, пока роль думает;
    ///   ревью не затирает уже готовый ответ исполнителя.
    /// - Зависимости: `messageStore`, `streamingText`.
    package func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) async {
        await MainActor.run {
            if let sid = messageID.flatMap({ messageStore.sessionID(owningMessageID: $0) })
                ?? messageStore.currentSessionID {
                GenerationLogStore.shared.log(
                    sessionID: sid,
                    "role \(role.displayName) → \(assignment.providerID)/\(assignment.modelID)")
            }
            appState.isLoading = true
            appState.beginGeneration(sessionID: messageID.flatMap { messageStore.sessionID(owningMessageID: $0) } ?? messageStore.currentSessionID)
            let line = "⚙️ \(role.displayName) → \(assignment.providerID)/\(assignment.modelID)…"
            guard let messageID else { return }
            streamingText = line
            messageStore.update(id: messageID) { $0.content = line }
        }
    }

    /// - Вход: текст, id чата. - Выход: нет.
    /// - Что: системная строка в ленте (не входит в историю модели).
    /// - Зависимости: `TurnNoticeBuilder`, `messageStore`.
    package func appendRouteNotice(_ text: String, sessionID: String?) async {
        await MainActor.run {
            messageStore.append(TurnNoticeBuilder.warningNotice(text), to: sessionID)
        }
    }

    /// - Вход: id чата. - Выход: id нового сообщения ассистента.
    /// - Что: новый пузырь для ответа исправления, ход снова «идёт».
    /// - Зависимости: `messageStore`, `appState`, `currentAssistantMessageID`.
    package func startCorrectionMessage(sessionID: String?) async -> String {
        let id = UUID().uuidString
        await MainActor.run {
            messageStore.append(Message(id: id, role: .assistant, content: "", isStreaming: true), to: sessionID)
            currentAssistantMessageID = id
            appState.isLoading = true
            appState.beginGeneration(sessionID: sessionID)
            streamingText = ""
        }
        return id
    }

    /// Closes the turn: journal, route chips, final text where no writer
    /// answered, chat state back to idle.
    ///
    /// Вход: ход, id последнего ответа, журнал, текст итога (nil — оставить
    /// ответ исполнителя), был ли исполнитель.
    /// Выход: нет.
    /// Что: журнал пишется всегда, в том числе при ошибке и остановке.
    /// Зависимости: `AppState.recordRouteJournalEntry`, `RoutedTurnLogic.chips`.
    package func finishRoutedToolTurn(_ input: RoutedToolTurnInput,
                              messageID: String,
                              entries: [TurnRouteJournalEntry],
                              text: String?,
                              writerAnswered: Bool = false) async {
        await MainActor.run {
            if let sid = input.sendSessionID ?? messageStore.currentSessionID {
                GenerationLogStore.shared.log(
                    sessionID: sid,
                    "routed tool turn finish entries=\(entries.count) text=\(text?.count ?? 0) chars")
            }
            for entry in entries { appState.recordRouteJournalEntry(entry) }
            let chips = RoutedTurnLogic.chips(entries: entries)
            messageStore.update(id: messageID) { msg in
                if let text, !writerAnswered {
                    msg.content = ToolProtocolStripping.visibleText(from: text)
                }
                msg.parts.removeAll { if case .routeInfo = $0 { return true } else { return false } }
                if !chips.isEmpty { msg.parts.append(.routeInfo(chips: chips)) }
                msg.isFinished = true
                msg.setStreaming(false)
            }
            appState.isLoading = false
            appState.endGeneration(sessionID: input.sendSessionID)
            streamingText = ""
            currentAssistantMessageID = nil
        }
    }
}
