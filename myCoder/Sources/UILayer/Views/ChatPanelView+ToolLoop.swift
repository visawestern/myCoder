import Foundation
import AppKit

/// Декомпозиция `ChatPanelView` (audit B3): tool-loop-хелперы прямых
/// OpenAI-совместимых провайдеров вынесены из God-файла целиком, без
/// изменения тел. Никакого изменения поведения — только переезд в
/// отдельный extension-файл, чтобы `ChatPanelView.swift` уменьшался.
extension ChatPanelView {

    /// Стримит один ход напрямую в сообщение чата; при SSE-отказе
    /// провайдера (400/405/422/501) падает на одноразовый completion.
    ///
    /// Вход: endpoint/key/model, сообщения, параметры модели, id assistant-
    /// сообщения, текущий таймлайн. Выход: `DirectChatResult`.
    /// What: стримит ход в сообщение чата с откатом на одноразовый completion при SSE-ошибках провайдера.
    /// Зависимости: `DirectChatStreamer`, `DirectChatClient`, `messageStore`.
    package func streamDirectChat(
        baseURL: String,
        apiKey: String?,
        model: String,
        messages: [DirectChatMessage],
        parameters: ModelCallParameters,
        assistantID: String,
        timelineParts: [MessagePartContent],
        nativeTools: [[String: Any]]? = nil
    ) async throws -> DirectChatResult {
        let notifyQuotaWait = { (message: String) in
            if let sid = self.messageStore.sessionID(owningMessageID: assistantID)
                ?? self.messageStore.currentSessionID {
                GenerationLogStore.shared.log(sessionID: sid, "quota wait: \(message)")
            }
            self.messageStore.update(id: assistantID) { msg in
                let statusLine = "⏳ \(message)"
                if !msg.content.contains(statusLine) {
                    msg.content = msg.content.isEmpty ? statusLine : msg.content + "\n" + statusLine
                }
            }
        }
        do {
            // Живая карточка вызова инструмента (п. 7.1): время начала блока и
            // последний залогированный размер в КБ.
            var cardStartedAt: Date?
            var lastCardLoggedKB = 0
            let silenceMinutes = appState.settings.streamSilenceMinutes
            let result = try await DirectChatStreamer.stream(
                baseURL: baseURL,
                apiKey: apiKey,
                model: model,
                messages: messages,
                parameters: parameters,
                silenceMinutes: silenceMinutes,
                tools: nativeTools,
                reconnectSignal: streamReconnectSignal,
                onQuotaWait: notifyQuotaWait,
                onNotice: { note in
                    if let sid = self.messageStore.sessionID(owningMessageID: assistantID)
                        ?? self.messageStore.currentSessionID {
                        GenerationLogStore.shared.log(sessionID: sid, note)
                    }
                    self.messageStore.update(id: assistantID) { msg in
                        msg.parts = AssistantTurnPartsLogic.upsertRetryNote(msg.parts, text: "ℹ️ \(note)")
                    }
                },
                onSilence: { text in
                    guard let sid = self.messageStore.sessionID(owningMessageID: assistantID)
                        ?? self.messageStore.currentSessionID else { return }
                    GenerationLogStore.shared.setStatus(
                        sessionID: sid, text.map { "⏳ " + $0 })
                },
                onSilenceCard: { message in
                    self.silenceReconnectMessage = message
                },
                onConsole: { line in
                    if let sid = self.messageStore.sessionID(owningMessageID: assistantID)
                        ?? self.messageStore.currentSessionID {
                        GenerationLogStore.shared.log(sessionID: sid, line)
                    }
                }
            ) { update in
                let reasoning = update.reasoning.isEmpty ? nil : update.reasoning
                // Пошёл ответ: провайдер здоров, статус ошибки/повтора неактуален (п. 7.3).
                ProviderHealthStore.shared.record(.ok, providerID: appState.selectedProviderID)
                if let sid = self.messageStore.sessionID(owningMessageID: assistantID) {
                    GenerationLogStore.shared.setStatus(sessionID: sid, nil)
                }
                let now = Date()
                if cardStartedAt == nil { cardStartedAt = now }
                let liveCard = StreamingToolCallCardLogic.card(
                    from: update.content, startedAt: cardStartedAt, now: now)
                if liveCard == nil { cardStartedAt = nil }
                self.messageStore.update(id: assistantID) { msg in
                    if !update.content.isEmpty {
                        msg.content = update.content
                    }
                    if let reasoning {
                        msg.reasoning = reasoning
                        if msg.reasoningStartedAt == nil {
                            msg.reasoningStartedAt = Date()
                        }
                    }
                    var parts = mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directStreamingParts(
                        timeline: timelineParts, reasoning: reasoning, answer: update.content))
                    if let liveCard {
                        parts.append(.orchestratorNote(liveCard.headline))
                    }
                    msg.parts = parts
                    msg.isStreaming = true
                }
                if let liveCard {
                    let kilobytes = liveCard.bytes / 4096
                    if kilobytes > lastCardLoggedKB {
                        lastCardLoggedKB = kilobytes
                        if let sid = self.messageStore.sessionID(owningMessageID: assistantID) {
                            GenerationLogStore.shared.log(
                                sessionID: sid, "streaming \(liveCard.toolName): \(liveCard.sizeText)")
                        }
                    }
                } else {
                    lastCardLoggedKB = 0
                }
            }
            let nextCount = OutputLimitWarningLogic.nextCount(
                finishReason: result.finishReason,
                previous: consecutiveTruncationCount,
                continuationsUsed: result.continuationsUsed)
            if StreamContinuationLogic.isCutByOutputLimit(finishReason: result.finishReason) {
                // Блок вызова оборван лимитом: карточка честно помечает обрыв
                // (п. 7.1 ↔ п. 1.1), а не исчезает молча.
                self.messageStore.update(id: assistantID) { msg in
                    if let card = StreamingToolCallCardLogic.card(
                        from: msg.content, startedAt: nil, now: Date(), truncatedByLimit: true) {
                        msg.parts.append(.orchestratorNote(card.truncatedHeadline))
                    }
                }
            }
            await MainActor.run {
                self.consecutiveTruncationCount = nextCount
                if OutputLimitWarningLogic.shouldShowCard(count: nextCount) {
                    self.outputLimitWarningMessage = OutputLimitWarningLogic.cardMessage(
                        limit: result.usage?.completionTokens ?? parameters.maxTokens)
                    self.consecutiveTruncationCount = 0
                }
            }
            return result
        } catch let error as DirectChatError {
            // Состояние провайдера в статус-баре совпадает с последним ответом
            // (книга, п. 7.3): лимит/ключ/недоступность видны сразу.
            ProviderHealthStore.shared.record(
                ProviderHealthLogic.classify(error: error),
                providerID: appState.selectedProviderID)
            // A provider that does not implement SSE answers 400/405/422/501.
            if case .http(let status, _) = error,
               [400, 405, 422, 501].contains(status) {
                if let sid = self.messageStore.sessionID(owningMessageID: assistantID)
                    ?? self.messageStore.currentSessionID {
                    GenerationLogStore.shared.log(
                        sessionID: sid, "SSE failed HTTP \(status) → completion fallback")
                }
                return try await DirectChatClient.send(
                    baseURL: baseURL,
                    apiKey: apiKey,
                    model: model,
                    messages: messages,
                    parameters: parameters,
                    onQuotaWait: notifyQuotaWait
                )
            }
            throw error
        }
    }

    /// Строит launcher субагентов для текущей сессии/проекта.
    ///
    /// Вход: корень проекта, транспорт субагента, id чата.
    /// Выход: closure `(description, prompt) async -> String`.
    /// Зависимости: `SubagentRunner`, `appState`, `messageStore`.
    package func subagentLauncher(
        projectRoot: String,
        transport: SubagentRunner.Transport,
        sessionID: String?,
        workingRoot: String? = nil
    ) -> (String, String) async -> String {
        let parentSessionID = sessionID
            ?? messageStore.currentSessionID
            ?? appState.selectedSession?.id
            ?? ""
        let projectKey = appState.selectedWorkspace?.id ?? ChatSession.standaloneProjectKey
        let directory = appState.selectedWorkspace?.path ?? ChatSession.standaloneProjectKey
        let context = SubagentRunner.Context(
            parentSessionID: parentSessionID,
            projectKey: projectKey,
            directory: directory,
            projectRoot: projectRoot,
            transport: transport,
            workingRoot: workingRoot
        )
        return { description, prompt in
            await SubagentRunner.launch(description: description, prompt: prompt, context: context)
        }
    }

    /// Подготавливает локальные tool-вызовы: валидация, denial для
    /// read-only режимов, approval для требующих доступа.
    ///
    /// Вход: вызовы, модельный контекст, корень проекта, уровень доступа,
    /// режим агента, «ход читал внешний источник» (п. 8.2). Выход: `[PreparedLocalToolCall]`.
    /// Зависимости: `WebToolProtocolEmulator`, `PlanModeToolPolicy`,
    /// `WebToolAccessGate`, `OutOfProjectAccessLogic`.
    package func prepareLocalToolCalls(
        _ calls: [WebToolCall],
        modelContext: String,
        projectRoot: String,
        accessLevel: AccessLevel,
        agentMode: AgentMode, afterExternalRead: Bool = false
    ) -> [PreparedLocalToolCall] {
        calls.map { call in
            let callID = UUID().uuidString
            var validationError = WebToolProtocolEmulator.validate(
                call, projectRoot: projectRoot, accessLevel: accessLevel
            )
            if call.arguments["__mycoder_truncated"] == "1", validationError == nil {
                validationError = .incompleteJSON
            }
            // MCP-тул подключённого рантайма — не «неизвестный»: валидацию
            // встроенной таблицы он не проходит по определению, решение по
            // нему принимает гейт доступа ниже (mcp__ → requireApproval).
            if case .unknownTool = validationError,
               LiveMCPRuntime.shared.mcpDescriptor(
                   forQualifiedName: WebToolProtocolEmulator.canonicalized(call).name) != nil {
                validationError = nil
            }
            // Plan/Compose modes are read-only: mutating tools are refused
            // right away, without a security prompt (user directive
            // 2026-10-30, extended to compose 2026-11-05).
            var denialReason: String?
            if case .deny(let reason) = PlanModeToolPolicy.decision(
                for: call, mode: agentMode
            ) {
                denialReason = reason
            }
            let permission = WebToolAccessGate.permission(
                for: call, accessLevel: accessLevel, projectRoot: projectRoot, afterExternalRead: afterExternalRead
            )
            if case .blocked(let reason) = permission, denialReason == nil {
                // Hard host policy (git through the shell): return the reason
                // to the model, never show an approval card for it.
                denialReason = reason
            }
            var approval: PendingToolApproval?
            if case .pathEscapesProject(let path) = validationError {
                // The path lies outside the project folder. The user is asked
                // for access instead of dead-ending the call with a validation
                // error the model can only apologize about.
                approval = PendingToolApproval(
                    callID: callID,
                    tool: call.name,
                    message: OutOfProjectAccessLogic.approvalMessage(
                        tool: call.name,
                        path: path,
                        projectRoot: projectRoot
                    ),
                    accessGrant: OutOfProjectAccessLogic.grantRoot(forPath: path)
                )
            } else if validationError == nil,
                      denialReason == nil,
                      !PlanModeToolPolicy.bypassesApproval(for: call, mode: agentMode),
                      permission == .requireApproval {
                let details = WebToolApprovalDetails(
                    call: call,
                    projectRoot: projectRoot,
                    modelContext: modelContext
                )
                approval = PendingToolApproval(
                    callID: callID,
                    tool: call.name,
                    message: details.formattedMessage,
                    isDestructive: details.isDestructive, requiresUserVerdict: afterExternalRead
                )
            }
            return PreparedLocalToolCall(
                call: call,
                callID: callID,
                validationError: validationError,
                approval: denialReason == nil ? approval : nil,
                denialReason: denialReason
            )
        }
    }

    /// Outcome of an out-of-project access request.
    package enum OutOfProjectAccessOutcome {
        case allowed(grantedRoots: [String])
        case denied(message: String)
        case notApplicable
    }

    /// Ask the user for access to a folder outside the project folder.
    ///
    /// A path outside the project is not a dead end: the user decides. An
    /// approved grant lets the call run, a refusal is reported back to the
    /// model as a denial (so it stops retrying and asks the user instead).
    @MainActor
    package func resolveOutOfProjectAccess(
        _ item: PreparedLocalToolCall,
        assistantID: String
    ) async -> OutOfProjectAccessOutcome {
        guard case .pathEscapesProject(let path)? = item.validationError else {
            return .notApplicable
        }
        guard let approval = item.approval else { return .notApplicable }
        let approved = await awaitLocalToolApproval(approval, assistantID: assistantID)
        guard !Task.isCancelled else { return .notApplicable }
        guard approved else {
            return .denied(message: OutOfProjectAccessLogic.denialMessage(
                tool: item.call.name,
                path: path
            ))
        }
        return .allowed(grantedRoots: [approval.accessGrant].compactMap { $0 })
    }

    /// Регистрирует все ожидающие approvals одного сообщения в центре
    /// approvals и показывает уведомления.
    ///
    /// Вход: approvals, id assistant-сообщения. Выход: нет.
    /// Зависимости: `ToolApprovalCenter`, `appState`, `messageStore`.
    @MainActor
    package func enqueueLocalToolApprovals(
        _ approvals: [PendingToolApproval],
        assistantID: String
    ) {
        guard !approvals.isEmpty else { return }
        let sessionID = messageStore.currentSessionID
            ?? appState.selectedSession?.id
            ?? ""
        let sessionTitle = appState.sessions.first(where: { $0.id == sessionID })?.title
            ?? appState.selectedSession?.title
            ?? "myCoder"
        var needsUserAttention = false
        for approval in approvals {
            ToolApprovalCenter.shared.register(
                approval,
                sessionID: sessionID,
                assistantID: assistantID
            )
            // Оркестратор решает сам (owner directive 2026-12-06): карточка
            // мигнёт до вердикта, но уведомление/звук пользователю не нужны.
            // Деструктивные здесь не оказываются (гейт в хелпере).
            if orchestratorShouldAutoApprove(approval) {
                scheduleOrchestratorApproval(approval, sessionID: sessionID)
                continue
            }
            needsUserAttention = true
            appState.notificationService.add(AppNotification(
                id: approval.id,
                title: "Tool approval needed",
                message: "\(approval.tool) is waiting in \(sessionTitle). Allow or deny it in the chat.",
                type: .info,
                action: sessionID.isEmpty
                    ? nil
                    : .openMessage(sessionID: sessionID, messageID: assistantID)
            ))
        }
        messageStore.update(id: assistantID) { msg in
            let existing = Set(msg.pendingApprovals.map(\.id))
            msg.pendingApprovals.append(contentsOf: approvals.filter { !existing.contains($0.id) })
            msg.isStreaming = true
        }
        MyCoderAPIServer.appendLog(
            "⏸ queued local tool approvals: " + approvals.map { "\($0.tool) id=\($0.id)" }.joined(separator: ", ")
        )
        let consoleSession = messageStore.sessionID(owningMessageID: assistantID)
        let names = approvals.map(\.tool).joined(separator: ", ")
        Task { await ChatConsoleLog.record(consoleSession, "⏸ approval requested: \(names)") }
        if let consoleSession {
            GenerationLogStore.shared.setStatus(sessionID: consoleSession, "⏸ " + L.t("Waiting for your approval: %@", names))
        }
        if needsUserAttention { playLocalApprovalSound() }
    }

    /// Исполняет один вызов локального текстового цикла (MiMo Serve).
    /// Деструктивная shell-команда сначала показывает КРАСНУЮ карточку и
    /// ждёт вердикт; остальные вызовы идут через обычный гейт исполнителя.
    ///
    /// Вход: вызов, исполнитель, id assistant-сообщения.
    /// Выход: результат инструмента.
    /// Зависимости: `DestructiveCommandApprovalLogic`,
    /// `enqueueLocalToolApprovals`, `awaitLocalToolApproval`.
    @MainActor
    package func executeWithDestructiveApproval(
        _ call: WebToolCall,
        executor: ProjectWebToolExecutor,
        assistantID: String
    ) async -> String {
        guard let approval = DestructiveCommandApprovalLogic.approval(
            call: call, projectRoot: executor.projectRoot
        ) else {
            return await executor.execute(call)
        }
        enqueueLocalToolApprovals([approval], assistantID: assistantID)
        let approved = await awaitLocalToolApproval(approval, assistantID: assistantID)
        guard approved else { return DestructiveCommandApprovalLogic.denialMessage }
        return await executor.execute(call, userApproved: true, destructiveCardApproved: true)
    }

    /// Показывает интерактивный вопрос: карточка над композером, простое
    /// (не warning/error) уведомление и короткий звук «вопрошания».
    ///
    /// Вход: ожидающий вопрос или nil (скрыть).
    /// Выход: нет.
    /// Зависимости: `appState`, `QuestionSoundPlayer`, `AppNotification`.
    @MainActor
    package func presentLocalQuestion(_ pending: PendingQuestionRequest?) {
        if let pending {
            let sessionID = messageStore.currentSessionID
                ?? appState.selectedSession?.id
                ?? ""
            let bound = pending.withSessionID(sessionID)
            appState.pendingQuestionRequest = bound
            QuestionSoundPlayer.play()
            let prompt = bound.questions.first?.prompt ?? ""
            appState.notificationService.add(AppNotification(
                id: pending.requestID,
                title: L.t(AppLocalizationKey.locInteractiveQuestion),
                message: prompt,
                type: .info,
                action: sessionID.isEmpty ? nil : .openSession(sessionID)
            ))
        } else {
            appState.pendingQuestionRequest = nil
        }
    }

    /// Ждёт вердикт пользователя по одному approval.
    ///
    /// Вход: approval, id assistant-сообщения. Выход: Bool (approved).
    /// Зависимости: `ToolApprovalCenter`, `messageStore`, `appState`.
    @MainActor
    package func awaitLocalToolApproval(
        _ approval: PendingToolApproval,
        assistantID: String
    ) async -> Bool {
        let approved = await ToolApprovalCenter.shared.awaitVerdict(id: approval.id)
        messageStore.update(id: assistantID) { msg in
            msg.pendingApprovals.removeAll { $0.id == approval.id }
            msg.isStreaming = true
        }
        appState.notificationService.remove(approval.id)
        MyCoderAPIServer.appendLog(
            "⏸ local tool approval resolved: \(approval.tool) approved=\(approved) id=\(approval.id)"
        )
        let consoleSession = messageStore.sessionID(owningMessageID: assistantID)
        if let consoleSession { GenerationLogStore.shared.setStatus(sessionID: consoleSession, nil) }
        Task { await ChatConsoleLog.record(consoleSession, "⏵ approval \(approved ? "granted" : "denied"): \(approval.tool)") }
        return approved
    }

    /// Переприкрепляет ожидающие approvals после переключения чата.
    ///
    /// Вход: id сессии. Выход: нет.
    /// Зависимости: `ToolApprovalCenter`, `messageStore`.
    @MainActor
    package func reattachPendingApprovals(sessionID: String) {
        let assistantIDs = Set(
            messageStore.messages
                .filter { $0.role == .assistant }
                .map(\.id)
        )
        let grouped = ToolApprovalCenter.shared.pendingApprovals(matchingAssistantIDs: assistantIDs)
        guard !grouped.isEmpty else { return }
        messageStore.setPendingApprovals(grouped)
    }

    /// Публикует таймлайн прямого хода без итогового ответа.
    ///
    /// Вход: таймлайн хода, id assistant-сообщения. Выход: нет.
    /// Что: сокращение для частого `publishToolParts(directTimelineParts(…, answer: ""))`.
    /// Зависимости: `AssistantTurnPartsLogic`, `publishToolParts`.
    @MainActor
    package func publishTimeline(_ timeline: [MessagePartContent], assistantID: String) {
        publishToolParts(
            AssistantTurnPartsLogic.directTimelineParts(timeline: timeline, answer: ""),
            assistantID: assistantID
        )
    }

    /// Слить замену частей с сохранением служебных заметок хода.
    ///
    /// - Input: `existing` — текущие части сообщения; `replacement` — новые.
    /// - Output: части со спойлером сборки контекста первым и retry-заметкой
    ///   перед финальным текстом.
    /// - What: единый шов для всех публикаций таймлайна (стрим/финал/тулы),
    ///   чтобы перезапись `parts` не сносила видимые в чате события.
    /// - Dependencies: `MessageResponseMergeLogic`, `AssistantTurnPartsLogic`.
    package func mergedDisplayParts(
        existing: [MessagePartContent],
        into replacement: [MessagePartContent]
    ) -> [MessagePartContent] {
        AssistantTurnPartsLogic.preservingRetryNotes(
            from: existing,
            into: MessageResponseMergeLogic.preservingContextAssemblyParts(
                from: existing, into: replacement))
    }

    /// Публикует таймлайн-части в сообщение чата (стриминг).
    ///
    /// Вход: части, id assistant-сообщения, опциональный контент.
    /// Выход: нет. Зависимости: `messageStore`.
    @MainActor
    package func publishToolParts(
        _ parts: [MessagePartContent],
        assistantID: String,
        content: String? = nil
    ) {
        messageStore.update(id: assistantID) { msg in
            msg.parts = mergedDisplayParts(existing: msg.parts, into: parts)
            if let content { msg.content = content }
            msg.isStreaming = true
        }
    }

    /// Проигрывает звук для ожидающего approval.
    ///
    /// Вход: нет. Выход: нет. Зависимости: `NSSound`.
    package func playLocalApprovalSound() {
        if let sound = NSSound(named: NSSound.Name("Glass")) {
            sound.play()
        } else {
            NSSound.beep()
        }
    }

    /// Параллельный батч одного ответа модели (owner 2026-12-08): независимые
    /// вызовы исполняются конкурентно с дедупом одинаковых; результаты —
    /// по callID для применения в исходном порядке вызывающим циклом.
    ///
    /// - Input: prepared calls, executor, repeat cache хода (inout).
    /// - Output: `[callID: result]` для параллельных элементов.
    /// - What: находит подряд идущие eligible-серии, дедуплицирует по repeat-ключу,
    ///   консультирует кэш хода и исполняет уникальные через task group.
    /// - Dependencies: `ParallelToolBatchLogic`, `ToolCallRepeatCache`, executor.
    package func parallelToolResults(
        _ prepared: [PreparedLocalToolCall],
        executor: ProjectWebToolExecutor,
        repeatCache: inout ToolCallRepeatCache
    ) async -> [String: String] {
            func isParallelItem(_ item: PreparedLocalToolCall) -> Bool {
                ParallelToolBatchLogic.isEligible(item.call)
                    && item.denialReason == nil
                    && item.validationError == nil
                    && item.approval == nil
            }
            var parallelResults: [String: String] = [:]
            do {
                var start = 0
                while start < prepared.count {
                    guard isParallelItem(prepared[start]) else { start += 1; continue }
                    var end = start
                    while end < prepared.count, isParallelItem(prepared[end]) { end += 1 }
                    let slice = Array(prepared[start..<end])
                    // Дедуп внутри батча: одинаковые вызовы выполняем один раз,
                    // результат раздаём всем дублям; кэш хода закрывает повторы
                    // из прошлых итераций.
                    var uniqueItems: [PreparedLocalToolCall] = []
                    var seenKeys: Set<String> = []
                    for item in slice where seenKeys.insert(ToolCallRepeatCache.key(for: item.call)).inserted {
                        uniqueItems.append(item)
                    }
                    var toExecute: [PreparedLocalToolCall] = []
                    for item in uniqueItems {
                        if let cached = repeatCache.cachedResult(for: item.call) {
                            parallelResults[item.callID] = cached
                        } else {
                            toExecute.append(item)
                        }
                    }
                    let groupExecutor = executor
                    let collected = await withTaskGroup(of: (Int, String).self) { group in
                        for (offset, item) in toExecute.enumerated() {
                            group.addTask { (offset, await groupExecutor.execute(item.call, userApproved: true)) }
                        }
                        var byOffset: [Int: String] = [:]
                        for await (offset, result) in group { byOffset[offset] = result }
                        return byOffset
                    }
                    for (offset, item) in toExecute.enumerated() {
                        guard let result = collected[offset] else { continue }
                        repeatCache.record(call: item.call, result: result)
                        let dupKey = ToolCallRepeatCache.key(for: item.call)
                        for dup in slice where ToolCallRepeatCache.key(for: dup.call) == dupKey {
                            parallelResults[dup.callID] = result
                        }
                    }
                    start = end
                }
            }
        return parallelResults
    }
}
