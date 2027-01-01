import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging
/// Runs a `task` tool call as a real sub-agent chat: a child ChatSession is
/// created in the same database as the parent chat, every model response is
/// persisted there, and the final text is returned to the parent model as the
/// tool result. The right panel lists child sessions and navigation opens the
/// full transcript.
package enum SubagentRunner {
    package static let statusRunning = "running"
    package static let statusDone = "done"
    package static let statusFailed = "failed"

    /// Tools a sub-agent may run on its own. Anything that changes state
    /// (writes, git mutations, shell) is denied here — approvals belong to the
    /// parent chat, where the user sees the Allow/Deny card.
    package static let readOnlyTools: Set<String> = [
        "read_file", "list_dir", "grep", "glob", "todo_read", "task_list",
        "git_status", "git_diff", "git_log", "web_fetch",
        "code_search", "read_symbol"
    ]

    package static let maxToolIterations = 24

    /// - Input: инструменты, которые подагент получил в контракте.
    /// - Output: строки консоли: заголовок с числом и перечень имён, каждая
    ///   не длиннее 400 знаков.
    /// - What: тот же вид, что у строки контракта обычного хода (п. 2.3).
    /// - Dependencies: `WebEmulatedTool`.
    package static func contractLines(_ tools: [WebEmulatedTool]) -> [String] {
        var lines = ["контракт подагента: \(tools.count) инструментов"]
        var line = "включены:"
        for name in tools.map(\.rawValue) {
            if line.count + name.count + 2 > 400 {
                lines.append(line)
                line = "включены:"
            }
            line += (line == "включены:" ? " " : ", ") + name
        }
        if line != "включены:" { lines.append(line) }
        return lines
    }
    package static let maxTitleLength = 60

    /// Where the sub-agent model call goes. Mirrors the parent chat's send
    /// route so the child runs on the same provider the user selected.
    package enum Transport {
        case openAICompatible(baseURL: URL, apiKey: String, model: String)
        case unsupported(reason: String)
    }

    package struct Context {
        /// Strictly scoped external search for an independently assigned expected-task strategy review.
        var strategySearchAuthorization: ExpectedTaskStrategySearchAuthorization?
        /// Test-only transport injection; production remains the native web_search implementation.
        var strategySearchFetch: ((URL) async throws -> String)?
        package let parentSessionID: String
        package let projectKey: String
        package let directory: String
        package let projectRoot: String
        package let transport: Transport
        var directTransport: DirectChatTransport = URLSessionDirectChatTransport()
        /// Extra instructions appended to the sub-agent system prompt. Empty
        /// for legacy callers; the orchestrator fills them per task.
        package var directives: [String] = []
        /// Only the actual parent tool host may attach captured guidance.
        package var capturedGuidance: CapturedSubagentGuidance?
        var capturedChild: CapturedGuidedSubagentChildWitness?
        /// Tools this child may run on its own. Defaults to the read-only set.
        package var allowedTools: Set<String> = SubagentRunner.readOnlyTools
        /// Isolated worktree this child works in. Nil = the project itself;
        /// when set, the executor refuses every path outside it.
        package var workingRoot: String? = nil
        /// Одобрение вызова у РОДИТЕЛЯ (книга/владелец 17.12): карточка всплывает
        /// в родительском чате с пометкой субагента. nil — вызовы исполняются
        /// без карточки (read-only набор, прежнее поведение).
        package var approvalRequest: ((WebToolCall) async -> Bool)?
        /// Гейт квот приложения (книга, п. 3.4); nil — без учёта квот.
        package var quotaGate: QuotaGate?
        package var requestDomain: RoleRequestDomain?
        package var requestQuotaProviders: [CustomProvider]?
        package var console: ChatConsole?
        /// Сервисы инструментов приложения: фоновые команды субагента видны
        /// в панели терминала, память плана — общая с родителем.
        package var toolServices: ToolRuntimeServices

        package init(parentSessionID: String, projectKey: String, directory: String, projectRoot: String, transport: Transport, directives: [String] = [], allowedTools: Set<String> = SubagentRunner.readOnlyTools, workingRoot: String? = nil, approvalRequest: ((WebToolCall) async -> Bool)? = nil, quotaGate: QuotaGate? = nil, console: ChatConsole? = nil, toolServices: ToolRuntimeServices = ToolRuntimeServices()) {
            self.parentSessionID = parentSessionID
            self.projectKey = projectKey
            self.directory = directory
            self.projectRoot = projectRoot
            self.transport = transport
            self.directives = directives
            self.allowedTools = allowedTools
            self.workingRoot = workingRoot
            self.approvalRequest = approvalRequest
            self.quotaGate = quotaGate
            self.console = console
            self.toolServices = toolServices
        }

    }

    /// - Input: `description`.
    /// - Output: однострочный заголовок не длиннее `maxTitleLength`.
    /// - What: убирает переводы строк и trim, затем режет.
    /// - Dependencies: `maxTitleLength`.
    package static func title(for description: String) -> String {
        let cleaned = description
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxTitleLength else {
            return cleaned.isEmpty ? "Sub-agent" : cleaned
        }
        return String(cleaned.prefix(maxTitleLength - 1)) + "…"
    }

    /// - Input: `call`.
    /// - Output: true, если канонизированный инструмент read-only.
    /// - What: канонизирует имя и проверяет по `readOnlyTools`.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalized`, `readOnlyTools`.
    package static func isReadOnly(_ call: WebToolCall) -> Bool {
        let canonical = WebToolProtocolEmulator.canonicalized(call).name
        return readOnlyTools.contains(canonical)
    }

    /// - Input: `description` — назначение субагента; `prompt` — задание;
    ///   `context` — родительский чат/проект/транспорт.
    /// - Output: созданный дочерний `ChatSession` со статусом running.
    /// - What: фаза создания для API `subagent.spawn`: сессия и первое
    ///   сообщение пользователя пишутся сразу, запуск модели — отдельно
    ///   (`runChild`), чтобы вызывающий мог вернуть id до завершения работы.
    /// - Dependencies: `DatabaseBridge.createSubagentSession/saveMessage`, `title(for:)`.
    package static func makeChild(description: String, prompt: String, context: Context) -> ChatSession {
        let child = DatabaseBridge.shared.createSubagentSession(
            parentSessionID: context.parentSessionID,
            projectKey: context.projectKey,
            directory: context.directory,
            title: title(for: description)
        )
        NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
        DatabaseBridge.shared.saveMessage(
            Message(role: .user, content: prompt),
            sessionId: child.id
        )
        return child
    }

    /// - Input: `child` — сессия из `makeChild`; описание, prompt и контекст.
    /// - Output: `(text, failed)` — финальный текст и флаг сбоя транспорта.
    /// - What: фаза запуска: цикл «модель → read-only инструменты» до финала
    ///   или лимита итераций; статус сессии обновляется done/failed.
    /// - Dependencies: `callModel`, `ProjectWebToolExecutor`, `DatabaseBridge`.
    package static func runChild(_ child: ChatSession, description: String, prompt: String, context: Context) async -> (text: String, failed: Bool) {
        guard await guidedChildCurrent(child.id, context: context) else {
            _ = await settleChild(child.id, context: context, failed: true)
            return (CapturedSubagentGuidance.unavailable, true)
        }
        let basePrompt = context.capturedGuidance?.systemText
            ?? HarnessPromptQuality.subagentSystem(description: description)
        // Инструменты субагента обязаны быть описаны в его контексте: без
        // контракта модель отвечала «инструментов нет» (живой отчёт 17.12).
        let allowedTools = context.capturedGuidance.map { $0.allowedTools.intersection(context.allowedTools) }
            ?? context.allowedTools
        let toolList = WebEmulatedTool.allCases.filter { allowedTools.contains($0.rawValue) }
        let toolContract = toolList.isEmpty ? "" : """

        Use project-relative paths. Batch independent reads. Reserve the final round for an evidence-based report.
        Explicitly mark any check unavailable under this read-only contract as unverified.
        ## Your tools
        Call these tools with a ```tool JSON block; the host executes them and returns a tool_result:
        \(ToolInstructionGuide.build(tools: toolList, agentMode: context.capturedGuidance?.mode ?? .build))
        """
        // Контракт подагента виден в консоли его чата, как у обычного хода (п. 2.3).
        for line in contractLines(toolList) {
            await context.console?.record(child.id, line)
        }
        let systemPrompt = (context.directives.isEmpty || context.capturedGuidance != nil
            ? basePrompt
            : basePrompt + "\n\n" + context.directives.joined(separator: "\n")) + toolContract
        let assignedText = context.capturedGuidance?.userText(description: description, prompt: prompt) ?? prompt

        let boundaryRoot = context.workingRoot ?? context.projectRoot
        // Своя сессия субагента: его чек-лист, подтверждения работы и строки
        // консоли живут в дочернем чате, а не в общем списке проекта без
        // консоли — иначе пункт закрывался без видимой записи (книга, п. 1.5).
        var executor = ProjectWebToolExecutor(
            projectRoot: boundaryRoot,
            sessionId: child.id,
            accessLevel: context.capturedGuidance == nil ? .fullAccess : .askBeforeChanges,
            console: context.console,
            services: context.toolServices
        )
        executor.automaticDiagnostics = true
        executor.webSearchFetch = context.strategySearchFetch
        // A worker in an isolated worktree may only touch that worktree.
        executor.workerWorktreeRoot = context.workingRoot

        // Тот же цикл, что у чата, через общий TurnEngine (книга, п. 3.1):
        // транспорт подагента делает HTTP-раунд и персистит ответ, движок
        // одобряет и исполняет вызовы, запреты остаются в исполнителе.
        let transport = SubagentPromptTransport(context: context, childID: child.id)
        let engine = TurnEngine(
            transport: transport,
            executor: SubagentToolExecutor(
                boundaryRoot: boundaryRoot,
                allowedTools: allowedTools,
                executor: executor,
                approvalRequest: context.approvalRequest,
                guidance: context.capturedGuidance, capturedChild: context.capturedChild, childID: child.id,
                strategySearchAuthorization: context.strategySearchAuthorization),
            approvals: SubagentAutoApproval()
        )
        let outcome: (text: String, failed: Bool)
        do {
            let completion = try await engine.run(
                TurnRequest(messages: [
                    DirectChatMessage(role: "system", content: systemPrompt),
                    DirectChatMessage(role: "user", content: assignedText)
                ], model: "subagent"),
                maxIterations: maxToolIterations
            ) { event in
                guard case .toolFinished(let tool, let id, let result) = event,
                      context.capturedGuidance == nil, !Task.isCancelled else { return }
                let part = MessagePartContent.toolCall(name: tool, args: "", result: result, callID: id)
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    DatabaseBridge.shared.saveMessage(Message(role: .assistant, content: "", parts: [part],
                                                             isFinished: true), sessionId: child.id)
                }
            }
            guard await guidedChildCurrent(child.id, context: context) else { throw CancellationError() }
            outcome = (try await transport.response.completedText(completion), false)
        } catch {
            if context.capturedGuidance != nil, !(await guidedChildCurrent(child.id, context: context)) {
                outcome = (CapturedSubagentGuidance.unavailable, true)
            } else {
                outcome = ("error: \(error.localizedDescription)", true)
            }
        }
        guard await settleChild(child.id, context: context, failed: outcome.failed) else {
            return (CapturedSubagentGuidance.unavailable, true)
        }
        return outcome
    }

    /// - Input: `description`, `prompt`, `context` — как у `makeChild/runChild`.
    /// - Output: финальный текст субагента.
    /// - What: прежний синхронный путь (`makeChild` + `runChild`), поведение
    ///   для существующих вызывающих не меняется.
    /// - Dependencies: `makeChild`, `runChild`.
    package static func launch(description: String, prompt: String, context: Context) async -> String {
        if context.capturedGuidance != nil {
            guard let (child, capturedContext) = await makeGuidedChild(description: description, prompt: prompt, context: context)
            else { return CapturedSubagentGuidance.unavailable }
            return await runChild(child, description: description, prompt: prompt, context: capturedContext).text
        }
        let child = makeChild(description: description, prompt: prompt, context: context)
        return await runChild(child, description: description, prompt: prompt, context: context).text
    }

    /// - Input: `role`.
    /// - Output: `user`, `assistant` или `system`.
    /// - What: строковое имя роли.
    /// - Dependencies: `MessageRole`.
    package static func roleName(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

    /// - Input: история и контекст транспорта.
    /// - Output: ответ модели с причиной завершения, включая обрыв по лимиту.
    /// - What: по типу транспорта шлёт запрос (OpenAI-совместимый и др.).
    /// - Dependencies: `DirectChatClient.send`, `Context`, `Message`.
    fileprivate static func callModel(conversation: [Message], context: Context, childID: String) async throws -> DirectChatResult {
        switch context.transport {
        case .openAICompatible(let baseURL, let apiKey, let model):
            let authorization: DirectRequestDispatch.Authorization?
            if let guidance = context.capturedGuidance {
                guard let witness = context.capturedChild, guidance.matchesTransport(context.transport) else { throw CancellationError() }
                authorization = {
                    guard guidance.childCurrent(childID, witness: witness) else { throw CancellationError() }
                }
            } else { authorization = nil }
            return try await DirectChatClient.send(
                baseURL: baseURL.absoluteString,
                apiKey: apiKey,
                providerID: context.capturedGuidance?.providerID,
                model: model,
                messages: conversation.map { message in
                    DirectChatMessage(role: SubagentRunner.roleName(message.role), content: message.content)
                },
                parameters: ModelCallParameters(),
                transport: context.directTransport,
                quotaGate: context.quotaGate,
                quotaProviders: context.requestQuotaProviders,
                authorizeDispatch: authorization, diagnostics: context.requestDomain?.diagnostics ?? .live,
                roleRequestDomain: context.requestDomain
            )
        case .unsupported(let reason):
            return DirectChatResult(content: "error: \(reason)")
        }
    }
}

/// Авто-одобрение подагента: он работает без пользовательской карточки, а
/// запреты (чужой инструмент, путь вне проекта) проверяет исполнитель.
private struct SubagentAutoApproval: TurnApprovalGate {
    /// - Input: инструмент и аргументы.
    /// - Output: всегда <code>.allow</code> (вердикт без причины).
    /// - What: одобрение уже дано политикой подагента.
    /// - Dependencies: нет.
    func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
}

/// Исполнение вызова подагента: те же запреты, что были в ручном цикле.
private struct SubagentToolExecutor: TurnToolExecuting {
    let boundaryRoot: String
    let allowedTools: Set<String>
    let executor: ProjectWebToolExecutor
    /// Запрос одобрения у родителя для не-read-only вызовов (nil — без карточки).
    let approvalRequest: ((WebToolCall) async -> Bool)?
    let guidance: CapturedSubagentGuidance?
    let capturedChild: CapturedGuidedSubagentChildWitness?
    let childID: String
    let strategySearchAuthorization: ExpectedTaskStrategySearchAuthorization?

    /// - Input: вызов инструмента.
    /// - Output: результат или отказ текстом.
    /// - What: чужой инструмент и путь вне проекта отклоняются; мутирующий
    ///   вызов сначала спрашивает пользователя через родительский чат, затем
    ///   исполняется предодобренным исполнителем.
    /// - Dependencies: `WebToolProtocolEmulator`, `WebToolAccessGate`,
    ///   `ProjectWebToolExecutor`.
    func execute(_ call: WebToolCall) async -> String {
        let canonicalName = WebToolProtocolEmulator.canonicalized(call).name
        if !allowedTools.contains(canonicalName) {
            return "denied: \(call.name) may not run inside a sub-agent. Ask the parent agent to perform changes; report what you found instead."
        }
        if let outside = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: boundaryRoot) {
            return "denied: \(outside) is outside the project. A sub-agent may only read inside the project; ask the parent agent."
        }
        if canonicalName == WebEmulatedTool.webSearch.rawValue, let authority = strategySearchAuthorization {
            return await executor.executeStrategySearch(call, authority: authority, childID: childID)
        }
        if let guidance {
            guard let witness = capturedChild, await guidance.childCurrent(childID, witness: witness) else {
                return ToolCallSkipReason.cancelled.text
            }
            guard SubagentRunner.isReadOnly(call), guidance.allowedTools.contains(canonicalName),
                  case .matchedBuiltIn = guidance.boundary.decision(for: call, liveMCP: .absent)
            else { return CapturedTurnToolAdmission.Refusal.notAdvertised.modelText }
            var scoped = executor
            scoped.mcpRuntime = nil
            let child = childID
            scoped.capturedExecutionFence = CapturedToolExecutionFence(boundary: guidance.boundary, mode: guidance.mode,
                isCurrent: { guidance.childCurrent(child, witness: witness) })
            let result = await scoped.execute(call)
            guard await guidance.childCurrent(childID, witness: witness) else { return ToolCallSkipReason.cancelled.text }
            return result
        }
        if let approvalRequest, WebToolAccessGate.isMutating(call) {
            let allowed = await approvalRequest(call)
            guard allowed else {
                return "denied by the user: \(call.name) was not executed. Ask the parent agent how to proceed."
            }
        }
        return await executor.execute(call, userApproved: true)
    }
}

/// Транспорт подагента для `TurnEngine`: один HTTP-раунд `callModel`,
/// персист ответа в дочернюю сессию и нормализация текстовых вызовов.
private actor SubagentPromptTransport: ChatTransport {
    let context: SubagentRunner.Context
    let childID: String
    private(set) var response = NestedTurnResponse()

    init(context: SubagentRunner.Context, childID: String) {
        self.context = context
        self.childID = childID
    }

    /// - Input: запрос шага (история сообщений движка).
    /// - Output: поток событий транспорта.
    /// - What: делает раунд `callModel`, сохраняет ответ модели в дочернюю
    ///   сессию, уведомляет UI и отдаёт текст + разобранные вызовы.
    /// - Dependencies: `SubagentRunner.callModel`, `DatabaseBridge`,
    ///   `WebToolProtocolEmulator`, `NestedTurnResponse`.
    func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        var names: [String: String] = [:]
        for message in request.messages {
            for call in message.toolCalls ?? [] { names[call.id] = call.name }
        }
        let conversation = request.messages.map { message -> Message in
            let role = Self.messageRole(message.role)
            let content = message.role == "tool"
                ? WebToolProtocolEmulator.formatToolResult(
                    name: names[message.toolCallID ?? ""] ?? "tool",
                    result: message.content)
                : message.content
            return Message(role: role, content: content)
        }
        guard await SubagentRunner.guidedChildCurrent(childID, context: context) else { throw CancellationError() }
        var input = conversation
        if request.messages.filter({ $0.role == "assistant" }).count >= SubagentRunner.maxToolIterations - 1 {
            input.append(Message(role: .user, content: "Final round. Report verified findings and missing evidence now. No tool calls."))
        }
        let result = try await SubagentRunner.callModel(conversation: input, context: context, childID: childID)
        if context.capturedGuidance != nil {
            try await SubagentRunner.persistGuidedChildReply(result.content, childID: childID, context: context)
        } else {
            DatabaseBridge.shared.saveMessage(Message(role: .assistant, content: result.content, isFinished: true), sessionId: childID)
        }
        NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
        let events = response.events(content: result.content, finishReason: result.finishReason)
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    /// - Input: роль строкой из `DirectChatMessage`.
    /// - Output: роль `Message`.
    /// - What: tool-сообщения подагент видит как user (результат инструмента).
    /// - Dependencies: `MessageRole`.
    private static func messageRole(_ role: String) -> MessageRole {
        switch role {
        case "assistant": return .assistant
        case "system": return .system
        default: return .user
        }
    }
}

extension Notification.Name {
    package static let subagentSessionChanged = Notification.Name("com.mycoder.subagentSessionChanged")
}
