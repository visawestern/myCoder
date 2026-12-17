import Foundation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Состояние одного хода между движком, гейтом одобрений и исполнителем.
/// Живёт в ссылке: замыкания движка escaping, а вью — структура.
@MainActor
package final class DirectTurnEngineState {
    package var timelineParts: [MessagePartContent] = []
    package var activeModel: String
    package var repeatCache = ToolCallRepeatCache()
    /// Отпечатки вызовов, уже одобренных пользователем в этом ходе.
    package var approvedCalls: Set<String> = []
    /// Из них разрешённые именно на красной карточке разрушительной команды.
    package var destructiveApproved: Set<String> = []
    /// Вызовы без результата (для честной пометки при отмене).
    package var startedCalls: [String: String] = [:]
    package var finishedCalls: Set<String> = []
    package var finalText = ""
    package var finalUsage: UsageCapture?
    package var allRawEvents: [String] = []
    package var reasoningChunks: [String] = []
    package var reasoningStartedAt: Date?
    /// id фоновых задач, чей результат уже попал в чат.
    package var reportedBackgroundIDs: Set<String> = []

    package init(activeModel: String) {
        self.activeModel = activeModel
    }

    /// - Input: вызов инструмента.
    /// - Output: стабильный отпечаток имени и аргументов.
    /// - What: согласует решение гейта с исполнением (какой вызов одобрен).
    /// - Dependencies: нет.
    package static func fingerprint(_ call: WebToolCall) -> String {
        let args = call.arguments.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return call.name + "|" + args
    }
}

/// Транспорт прямого цикла для `TurnEngine`: оборачивает
/// `streamDirectChatRotating` (ротация моделей, повторы, часы тишины,
/// нативные tools) в события движка.
@MainActor
package final class ChatTurnTransport: ChatTransport {
    private let send: @MainActor
        (TurnRequest, @escaping @MainActor (DirectChatStreamUpdate) -> Void) async throws -> DirectChatResult

    package init(send: @escaping @MainActor
        (TurnRequest, @escaping @MainActor (DirectChatStreamUpdate) -> Void) async throws -> DirectChatResult) {
        self.send = send
    }

    /// - Input: запрос шага от движка.
    /// - Output: поток событий транспорта.
    /// - What: стримит один раунд, отдавая накопленный текст, reasoning
    ///   порциями, usage, затем вызовы (нативные и текстовые) и финал.
    /// - Dependencies: `send`, `WebToolProtocolEmulator`,
    ///   `StreamContinuationLogic`.
    package nonisolated func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    var lastReasoning = 0
                    let result = try await self.send(request) { update in
                        continuation.yield(.text(update.content))
                        if update.reasoning.count > lastReasoning {
                            continuation.yield(.reasoning(
                                String(update.reasoning.dropFirst(lastReasoning))))
                            lastReasoning = update.reasoning.count
                        }
                        if let usage = update.usage { continuation.yield(.usage(usage)) }
                    }
                    for call in result.toolCalls { continuation.yield(.toolCall(call)) }
                    if !StreamContinuationLogic.isCutByOutputLimit(finishReason: result.finishReason) {
                        for call in WebToolProtocolEmulator.parseToolCalls(from: result.content) {
                            let args = (try? JSONSerialization.data(withJSONObject: call.arguments))
                                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                            continuation.yield(.toolCall(NativeToolCall(
                                id: UUID().uuidString, name: call.name, arguments: args)))
                        }
                    }
                    if let usage = result.usage { continuation.yield(.usage(usage)) }
                    continuation.yield(.finish(reason: result.finishReason))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Исполнитель инструментов прямого хода поверх `ProjectWebToolExecutor`.
package struct ChatTurnToolExecutor: TurnToolExecuting {
    package let executeCall: (WebToolCall) async -> String

    package init(executeCall: @escaping (WebToolCall) async -> String) {
        self.executeCall = executeCall
    }

    /// - Input: вызов инструмента.
    /// - Output: результат исполнения.
    /// - What: проксирует замыкание вью.
    /// - Dependencies: `executeCall`.
    package func execute(_ call: WebToolCall) async -> String {
        await executeCall(call)
    }
}

/// Гейт одобрений прямого хода: карточки в чате и plan-политика.
package struct ChatTurnApprovalGate: TurnApprovalGate {
    /// Вызов и признак «ход уже читал внешний источник» (книга, п. 8.2).
    package let approveCall: (WebToolCall, Bool) async -> TurnApprovalVerdict

    package init(approveCall: @escaping (WebToolCall, Bool) async -> TurnApprovalVerdict) {
        self.approveCall = approveCall
    }

    /// - Input: имя инструмента и аргументы.
    /// - Output: вердикт с причиной для модели.
    /// - What: собирает вызов и делегирует решению вью (обычный путь).
    /// - Dependencies: `approveCall`.
    package func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        await approveCall(WebToolCall(name: tool, arguments: arguments), false)
    }

    /// - Input: имя мутирующего инструмента, аргументы, внешний источник.
    /// - Output: вердикт пользователя.
    /// - What: после внешнего чтения карточка обязательна (requiresUserVerdict).
    /// - Dependencies: `approveCall`.
    package func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict {
        await approveCall(WebToolCall(name: tool, arguments: arguments), true)
    }
}

extension ChatPanelView {
    /// - Input: вызов, исполнитель, id сообщения, корень проекта, режим,
    ///   контекст модели и состояние хода.
    /// - Output: вердикт «разрешить/отказать с причиной».
    /// - What: та же логика, что была в цикле DirectOpenAI: plan-режим,
    ///   валидация, граница проекта (карточка доступа), карточка одобрения.
    ///   Одобренные вызовы запоминаются для исполнителя.
    /// - Dependencies: `prepareLocalToolCalls`, `resolveOutOfProjectAccess`,
    ///   `enqueueLocalToolApprovals`, `awaitLocalToolApproval`.
    @MainActor
    package func engineApproval(for call: WebToolCall,
                                executor: ProjectWebToolExecutor,
                                assistantID: String,
                                projectRoot: String,
                                agentMode: AgentMode,
                                modelContext: String,
                                afterExternalRead: Bool = false,
                                state: DirectTurnEngineState) async -> TurnApprovalVerdict {
        let prepared = prepareLocalToolCalls(
            [call], modelContext: modelContext, projectRoot: projectRoot,
            accessLevel: appState.effectiveAccessLevel, agentMode: agentMode,
            afterExternalRead: afterExternalRead)
        guard let item = prepared.first else {
            return .deny(reason: "error: the call was not prepared")
        }
        if case .pathEscapesProject = item.validationError {
            // Карточка доступа регистрируется ДО ожидания вердикта: иначе
            // awaitVerdict ждёт approval, которого никто не показал (F10).
            if let approval = item.approval {
                enqueueLocalToolApprovals([approval], assistantID: assistantID)
            }
            switch await resolveOutOfProjectAccess(item, assistantID: assistantID) {
            case .allowed(let grantedRoots):
                if let error = WebToolProtocolEmulator.validate(
                    item.call, projectRoot: projectRoot,
                    accessLevel: appState.effectiveAccessLevel,
                    grantedRoots: grantedRoots) {
                    return .deny(reason: WebToolProtocolEmulator.validationResultText(
                        for: error, callName: call.name))
                }
                state.approvedCalls.insert(DirectTurnEngineState.fingerprint(call))
                return .allow
            case .denied(let message):
                return .deny(reason: message)
            case .notApplicable:
                break
            }
        }
        if let validationError = item.validationError {
            return .deny(reason: WebToolProtocolEmulator.validationResultText(
                for: validationError, callName: call.name))
        }
        if let denial = item.denialReason { return .deny(reason: denial) }
        if let approval = item.approval {
            enqueueLocalToolApprovals([approval], assistantID: assistantID)
            let approved = await awaitLocalToolApproval(approval, assistantID: assistantID)
            guard !Task.isCancelled else { return .deny(reason: "cancelled") }
            guard approved else {
                return .deny(reason: "user denied permission: \(call.name) was not executed.")
            }
            let key = DirectTurnEngineState.fingerprint(call)
            state.approvedCalls.insert(key)
            if approval.isDestructive { state.destructiveApproved.insert(key) }
        }
        return .allow
    }

    /// - Input: вызов, исполнитель, id сессии и состояние хода.
    /// - Output: результат инструмента.
    /// - What: вопросы обслуживает хост, повторный идентичный вызов берётся из
    ///   кэша, одобренный вызов идёт с `userApproved` (и красной карточкой),
    ///   остальные — через обычный гейт исполнителя.
    /// - Dependencies: `InteractiveQuestionRouter`, `ToolCallRepeatCache`,
    ///   `ProjectWebToolExecutor`.
    @MainActor
    package func engineExecute(_ call: WebToolCall,
                               executor: ProjectWebToolExecutor,
                               sessionID: String?,
                               state: DirectTurnEngineState) async -> String {
        if let questionResult = await InteractiveQuestionRouter.routeIfQuestion(
            call: call,
            sessionID: sessionID ?? "",
            present: { pending in self.presentLocalQuestion(pending) }) {
            return questionResult
        }
        if let cached = state.repeatCache.cachedResult(for: call) {
            return cached + "\n[identical call already executed in this turn — cached result returned, tool not re-run]"
        }
        let key = DirectTurnEngineState.fingerprint(call)
        let approved = state.approvedCalls.contains(key)
        let destructive = state.destructiveApproved.contains(key)
        let result = approved
            ? await executor.execute(call, userApproved: true, destructiveCardApproved: destructive)
            : await executor.execute(call)
        state.repeatCache.record(call: call, result: result)
        return result
    }

    /// - Input: событие движка, id сообщения/сессии, корень проекта, флаг
    ///   projectless и состояние хода.
    /// - Output: нет.
    /// - What: обновляет сообщение, таймлайн и панель плана по событиям хода.
    /// - Dependencies: `AssistantTurnPartsLogic`, `localToolParts`,
    ///   `publishTimeline`, `TodoPanelSyncLogic`, `ProjectTodoStore`.
    @MainActor
    package func reduceEngineEvent(_ event: TurnEvent,
                                   assistantID: String,
                                   sessionID: String?,
                                   projectRoot: String,
                                   isProjectless: Bool,
                                   state: DirectTurnEngineState) {
        switch event {
        case .text(let text):
            state.finalText = text
            messageStore.update(id: assistantID) { msg in
                if !text.isEmpty { msg.content = text }
                let reasoning = state.reasoningChunks.isEmpty
                    ? nil : state.reasoningChunks.joined()
                msg.parts = mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directStreamingParts(
                    timeline: state.timelineParts, reasoning: reasoning, answer: text))
                msg.isStreaming = true
            }
        case .reasoning(let chunk):
            state.reasoningChunks.append(chunk)
            if state.reasoningStartedAt == nil { state.reasoningStartedAt = Date() }
        case .toolStarted(let tool, let arguments, let callID):
            // Проза прошлой итерации перед вызовом сохраняется в таймлайне
            // (иначе оставался только последний текст ответа).
            let prose = ToolProtocolStripping.visibleText(from: state.finalText)
            if !prose.isEmpty, !state.timelineParts.contains(where: {
                if case .text(let existing) = $0 { return existing == prose }
                return false
            }) {
                state.timelineParts.append(.text(prose))
            }
            state.startedCalls[callID] = tool
            let args = arguments.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            state.timelineParts.append(.toolCall(name: tool, args: args, result: nil, callID: callID))
            // Живая карточка вызова видна до результата, а не после.
            publishTimeline(state.timelineParts, assistantID: assistantID)
        case .toolFinished(let tool, let callID, let result):
            state.finishedCalls.insert(callID)
            // Отклонённый/невалидный вызов тоже обязан попасть под спойлер
            // с причиной, а не исчезнуть.
            if !state.timelineParts.contains(where: {
                if case .toolCall(_, _, _, let id) = $0 { return id == callID }
                return false
            }) {
                state.timelineParts.append(.toolCall(name: tool, args: "", result: nil, callID: callID))
            }
            state.timelineParts = localToolParts(state.timelineParts, settingResult: result, callID: callID)
            publishTimeline(state.timelineParts, assistantID: assistantID)
            if TodoPanelSyncLogic.updatesChecklist(toolName: tool) {
                // Читаем чеклист напрямую из хранилища: замыкание событий
                // @Sendable и не может держать не-Sendable исполнитель.
                let todoItems = ProjectTodoStore.loadItems(
                    projectPath: projectRoot, sessionID: sessionID,
                    isProjectless: isProjectless)
                let steps = TodoPanelSyncLogic.steps(fromTodoItems: todoItems)
                appState.setSteps(steps, for: sessionID)
                if !steps.isEmpty { appState.showGoal = true }
                GoalPlanSyncService.sync(
                    todoItems: todoItems,
                    context: appState.goalContext(for: sessionID ?? ""))
            }
        case .usage(let usage):
            state.finalUsage = usage
        case .finished(let reason):
            // Лимит шагов: начатые вызовы не исполнились — честно помечаем.
            if reason == "iteration limit" {
                let notice = DirectTurnLoopLogic.limitNotice()
                for callID in state.startedCalls.keys where !state.finishedCalls.contains(callID) {
                    state.timelineParts = localToolParts(
                        state.timelineParts, settingResult: notice, callID: callID)
                }
                publishTimeline(state.timelineParts, assistantID: assistantID)
            }
        case .externalSourceRead:
            break
        }
    }
}
