import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServicesLogging
/// What each role of the router may touch (owner 2026-12-13): the planner and
/// the researcher only read, the reviewer only reads, and the roles that
/// write (execution, correction) run in the normal chat tool loop with the
/// same access level, approvals and destructive-command guard as a single
/// model. Roles without tools answer from the shared context alone.
package enum RoleToolAccess {
    /// Reading tools of the project: files, search, code graph and Git history.
    package static let projectReadTools: Set<String> = [
        "read_file", "list_dir", "grep", "glob", "todo_read", "task_list",
        "git_status", "git_diff", "git_log", "code_search", "read_symbol"
    ]
    /// Reading tools on the web (research only).
    package static let webReadTools: Set<String> = ["web_fetch", "web_search"]

    /// Tools a role may run on its own inside `RoleToolLoop`.
    ///
    /// - Input: роль. - Output: имена разрешённых инструментов (пусто — без инструментов).
    /// - What: планировщик и ревью читают проект, сбор контекста — ещё и веб;
    ///   пишущие роли здесь пусты — они идут через обычный цикл чата.
    /// - Dependencies: нет.
    package static func readTools(for role: ModelRole) -> Set<String> {
        switch role {
        case .planning, .review: return projectReadTools
        case .research: return projectReadTools.union(webReadTools)
        case .dispatch, .execution, .correction, .compaction, .vision, .finalResponse, .toolCall:
            return []
        }
    }

    // These historical "read" names do not use the captured role's retained
    // storage owner: todo/task load a global/default plan manager, and graph
    // search/symbol lookup may open or update an index. They are not part of
    // automatic registered-role reads until exact read-only adapters exist.
    private static let unboundStorageTools: Set<String> = [
        "todo_read", "task_list", "code_search", "read_symbol"
    ]

    /// - Input: original role's proposed automatic tool names.
    /// - Output: only the verified registered-reader builtin routes.
    /// - What: deny unbound storage/index operations before schema rendering or any tool backend call.
    /// - Dependencies: existing read-only roles and exact builtin names.
    package static func capturedReaderTools(_ proposed: Set<String>) -> Set<String> {
        proposed.intersection(projectReadTools.union(webReadTools)).subtracting(unboundStorageTools)
    }

    /// - Input: assigned role and proposed names.
    /// - Output: its exact supported subset, never another role's web or write capabilities.
    /// - What: same deny-only set for the actual role prompt and physical executor.
    /// - Dependencies: capturedReaderTools and the pre-existing role access table.
    package static func capturedReaderTools(for role: ModelRole, proposed: Set<String>) -> Set<String> {
        capturedReaderTools(proposed.intersection(readTools(for: role)))
    }

    /// Whether a role changes files and runs commands (normal tool loop).
    ///
    /// - Input: роль. - Output: true для выполнения и исправления.
    /// - What: эти роли получают файлы и команды через обычный цикл чата.
    /// - Dependencies: нет.
    package static func writes(_ role: ModelRole) -> Bool {
        role == .execution || role == .correction
    }
}

/// Headless read-only tool loop for one router role. Works over ANY role
/// transport, because every round is one text request: the shared context,
/// the role's tool contract and the transcript of earlier tool results.
package struct RoleToolLoop {
    package typealias Send = (String) async throws -> ModelRoleResult
    package typealias Execute = (WebToolCall) async -> String

    package let role: ModelRole
    package let allowedTools: Set<String>
    package var maxIterations: Int

    package init(role: ModelRole, allowedTools: Set<String>, maxIterations: Int? = nil) {
        self.role = role
        self.allowedTools = allowedTools
        // Review may need several independent files. Give it the same finite
        // tool-round budget as child review; other role budgets stay unchanged.
        self.maxIterations = maxIterations ?? (role == .review ? 24 : 6)
    }

    /// Text that tells the role which tools it has and how to call them.
    ///
    /// - Input: роль и разрешённые инструменты.
    /// - Output: блок контракта (пусто, если инструментов нет).
    /// - What: протокол вызова и схемы только разрешённых инструментов.
    /// - Dependencies: `ToolInstructionGuide`, `WebEmulatedTool`.
    package func contract() -> String {
        guard !allowedTools.isEmpty else { return "" }
        let tools = WebEmulatedTool.allCases.filter { allowedTools.contains($0.rawValue) }
        let names = tools.map(\.rawValue).joined(separator: ", ")
        return """
        Role tools (\(role.displayName)): you may READ the project with: \(names). \
        Any other tool is refused for this role; do not try to change files or run commands. \
        When you have enough evidence, answer without a tool block.

        \(ToolInstructionGuide.build(tools: tools, agentMode: .plan))
        """
    }

    /// Runs the role until it answers without tool calls or the budget ends.
    ///
    /// - Input: общий вход роли (контекст + задание), отправка одного запроса
    ///   роли, исполнитель одного вызова инструмента.
    /// - Output: последний ответ роли (видимый текст) с суммой токенов и
    ///   всеми сырыми ответами.
    /// - What: тот же цикл, что у чата, но через общий `TurnEngine`: транспорт
    ///   роли нормализует текстовые вызовы в события, движок одобряет и
    ///   исполняет их, чужие инструменты отклоняются текстом, после лимита
    ///   идёт последний запрос «ответь без инструментов» (книга, п. 3.1).
    /// - Dependencies: `TurnEngine`, `RolePromptTransport`, `RoleToolExecutor`.
    package func run(baseInput: String,
                     send: @escaping Send,
                     execute: @escaping Execute) async throws -> ModelRoleResult {
        let contractText = contract()
        let transport = RolePromptTransport(
            basePrompt: contractText.isEmpty ? baseInput : baseInput + "\n\n" + contractText,
            maxRounds: contractText.isEmpty ? nil : maxIterations,
            send: send
        )
        let engine = TurnEngine(
            transport: transport,
            executor: RoleToolExecutor(allowedTools: allowedTools, role: role, execute: execute),
            approvals: RoleAutoApproval()
        )
        let completion = try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: baseInput)],
                        model: role.rawValue),
            maxIterations: maxIterations + 1
        ) { _ in }
        return try await transport.finalResult(completion)
    }

    /// - Input: usage ответа и накопленная сумма. - Output: новая сумма.
    /// - What: складывает токены кругов, nil не ломает сумму.
    /// - Dependencies: `ModelRoleUsage`.
    package static func adding(_ usage: ModelRoleUsage?, to total: ModelRoleUsage) -> ModelRoleUsage {
        ModelRoleUsage(
            inputTokens: (total.inputTokens ?? 0) + (usage?.inputTokens ?? 0),
            outputTokens: (total.outputTokens ?? 0) + (usage?.outputTokens ?? 0)
        )
    }
}

/// Авто-одобрение роли: инструменты роли уже ограничены белым списком, и роль
/// работает без пользовательской карточки (книга, п. 3.1).
private struct RoleAutoApproval: TurnApprovalGate {
    /// - Input: инструмент и аргументы.
    /// - Output: всегда <code>.allow</code> (вердикт без причины).
    /// - What: роль работает без пользовательской карточки.
    /// - Dependencies: нет.
    func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
}

/// Исполнение вызова роли: чужой инструмент отклоняется текстом, разрешённый
/// уходит в переданное замыкание (книга, п. 3.1).
private struct RoleToolExecutor: TurnToolExecuting {
    let allowedTools: Set<String>
    let role: ModelRole
    let execute: RoleToolLoop.Execute

    /// - Input: вызов инструмента.
    /// - Output: результат или отказ текстом.
    /// - What: чужой инструмент отклоняется, разрешённый исполняет замыкание.
    /// - Dependencies: `WebToolProtocolEmulator`, `RoleToolLoop.Execute`.
    func execute(_ call: WebToolCall) async -> String {
        let name = WebToolProtocolEmulator.canonicalized(call).name
        guard allowedTools.contains(name) else {
            return "denied: \(call.name) is not available to the \(role.displayName) role. It only reads; the executor makes changes."
        }
        return await execute(call)
    }
}

/// Ответ вложенного хода роли или подагента. Движок продолжает обычный
/// текст, а при обрыве вызова просит модель сформировать его заново.
struct NestedTurnResponse: Sendable {
    private var text = ""
    private var finishReason: String?
    private var requestedTools = false

    /// - Input: очередной ответ API, причина окончания и доступность инструментов.
    /// - Output: события одного раунда для движка.
    /// - What: склеивает продолжение текста, не исполняет блоки из обрезанного ответа.
    /// - Dependencies: `StreamContinuationLogic`, `TransportToolCalls`.
    mutating func events(content: String, reasoning: String? = nil, finishReason: String?,
                         toolsAllowed: Bool = true) -> [TransportEvent] {
        if StreamContinuationLogic.isCutByOutputLimit(finishReason: self.finishReason),
           !StreamContinuationLogic.looksLikeToolCallAttempt(text) {
            text = StreamContinuationLogic.stitch(existing: text, continuation: content)
        } else {
            text = content
        }
        self.finishReason = finishReason
        var events: [TransportEvent] = [.text(text)]
        if let reasoning, !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
        let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: finishReason)
        requestedTools = !calls.isEmpty
        if toolsAllowed { events.append(contentsOf: calls.map(TransportEvent.toolCall)) }
        events.append(.finish(reason: finishReason))
        return events
    }

    /// - Input: результат движка и состояние последнего ответа.
    /// - Output: полный ответ или ошибка провайдера.
    /// - What: после исчерпания повторов родителю нельзя отдавать обрезанный вызов как результат.
    /// - Dependencies: `TurnEngine.Completion`, `StreamContinuationLogic`, `OutputLimitWarningLogic`.
    func completedText(_ completion: TurnEngine.Completion) throws -> String {
        try Task.checkCancellation()
        guard !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) else {
            throw DirectChatError.provider(OutputLimitWarningLogic.cardMessage())
        }
        guard !requestedTools else {
            throw DirectChatError.provider(L.t(AppLocalizationKey.locWebIterationLimit))
        }
        guard completion == .finalAnswer else { throw DirectChatError.emptyResponse }
        return text
    }
}

/// Транспорт роли для `TurnEngine`: один текстовый запрос `send` превращается
/// в события, текстовые tool-блоки нормализуются в нативные вызовы, usage и
/// сырые ответы копятся здесь же (книга, п. 3.1).
private actor RolePromptTransport: ChatTransport {
    let basePrompt: String
    let maxRounds: Int?
    let send: RoleToolLoop.Send
    private var rounds = 0
    private var totals = ModelRoleUsage(inputTokens: 0, outputTokens: 0)
    private var raw: [String] = []
    private var last: ModelRoleResult?
    private var response = NestedTurnResponse()

    init(basePrompt: String, maxRounds: Int?, send: @escaping RoleToolLoop.Send) {
        self.basePrompt = basePrompt
        self.maxRounds = maxRounds
        self.send = send
    }

    /// - Input: запрос шага (история сообщений).
    /// - Output: поток событий транспорта.
    /// - What: делает один текстовый запрос send, копит usage/сырые ответы,
    ///   нормализует tool-блоки в нативные вызовы (кроме последнего раунда).
    /// - Dependencies: `send`, `render`, `NestedTurnResponse`.
    func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        rounds += 1
        let round = rounds
        var prompt = render(request.messages)
        if let maxRounds, round > maxRounds {
            prompt += "\n\nTool budget is used up. Answer now from the evidence above, without tool blocks."
        }
        let result = try await send(prompt)
        totals = RoleToolLoop.adding(result.usage, to: totals)
        raw.append(contentsOf: result.rawResponses ?? [])
        last = result
        let events = response.events(content: result.text, reasoning: result.reasoning,
                                     finishReason: result.finishReason, toolsAllowed: maxRounds.map { round <= $0 } ?? false)
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    /// - Input: причина остановки движка.
    /// - Output: полный ответ роли с суммой usage и сырыми ответами.
    /// - What: передаёт вызывающей роли видимый текст завершённого хода.
    /// - Dependencies: `NestedTurnResponse`, `ToolProtocolStripping`.
    func finalResult(_ completion: TurnEngine.Completion) throws -> ModelRoleResult {
        guard let last else { throw DirectChatError.emptyResponse }
        let text = try response.completedText(completion)
        let visible = ToolProtocolStripping.visibleText(from: text)
        return ModelRoleResult(
            text: visible.isEmpty ? text : visible,
            reasoning: last.reasoning,
            usage: totals,
            rawResponses: raw.isEmpty ? nil : raw,
            finishReason: last.finishReason
        )
    }

    /// Склеивает историю сообщений обратно в один текстовый запрос роли:
    /// базовый промпт, затем пары «предыдущий шаг + результаты инструментов».
    /// - Input: история сообщений движка.
    /// - Output: один текстовый запрос роли.
    /// - What: склеивает базовый промпт, затем пары «предыдущий шаг + результаты».
    /// - Dependencies: `WebToolProtocolEmulator.formatToolResult`.
    private func render(_ messages: [DirectChatMessage]) -> String {
        var transcript: [String] = []
        var names: [String: String] = [:]
        for message in messages.dropFirst() {
            switch message.role {
            case "assistant":
                for call in message.toolCalls ?? [] { names[call.id] = call.name }
                transcript.append("Your previous step:\n\(message.content)\n\nTool results:")
            case "tool":
                let name = names[message.toolCallID ?? ""] ?? "tool"
                let formatted = WebToolProtocolEmulator.formatToolResult(
                    name: name, result: message.content)
                if transcript.isEmpty {
                    transcript.append("Tool results:\n" + formatted)
                } else {
                    transcript[transcript.count - 1] += "\n" + formatted
                }
            default:
                transcript.append(message.content)
            }
        }
        return ([basePrompt] + transcript).joined(separator: "\n\n")
    }
}

/// Real executor for a role's read-only calls: the project's own tool
/// executor, fenced to the project folder (a role runs without a user card,
/// so it may never reach a path the chat would have to ask about).
package enum RoleToolExecutorFactory {
    /// - Input: exact saved registered reader scope, assigned role, proposed names and live owner callback.
    /// - Output: one captured builtin-only executor or a denial-only text path.
    /// - What: no standalone HOME, MCP, write or external path; verify live owner around physical reads.
    /// - Dependencies: ProjectWebToolExecutor, CapturedToolExecutionFence and ordinary read-only policy.
    package static func make(scope: CapturedRoutedReaderScope?, role: ModelRole, allowedTools: Set<String>,
                             current: @escaping @MainActor @Sendable () -> Bool,
                             console: ChatConsole? = nil, services: ToolRuntimeServices) -> RoleToolLoop.Execute {
        // No HOME/current-visible fallback, even when a model emits a tool block
        // on a text-only standalone or unknown project chat.
        guard let scope else { return { _ in CapturedTurnToolAdmission.Refusal.notAdvertised.modelText } }
        let projectRoot = scope.registry.owner.storedDirectory, sessionID = scope.registry.owner.sessionID
        let actualTools = RoleToolAccess.capturedReaderTools(for: role, proposed: allowedTools)
        let boundary = CapturedTurnToolAdmission(routedReaderTools: actualTools)
        var executor = ProjectWebToolExecutor(projectRoot: projectRoot, sessionId: sessionID,
            accessLevel: .askBeforeChanges, console: console, services: services)
        // These roles never advertised MCP; a forgiving live name lookup is not a route.
        executor.mcpRuntime = nil
        let base = executor
        return { call in
            guard !Task.isCancelled, await current(), !Task.isCancelled else { return ToolCallSkipReason.cancelled.text }
            guard case .matchedBuiltIn = boundary.decision(for: call, liveMCP: .absent)
            else { return CapturedTurnToolAdmission.Refusal.notAdvertised.modelText }
            await MainActor.run { console?.store.log(sessionID: sessionID, "routed tool \(call.name) start") }
            if let outside = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: projectRoot) {
                return "denied: \(outside) is outside the project. Router roles only read inside the project."
            }
            var scoped = base
            scoped.capturedExecutionFence = CapturedToolExecutionFence(boundary: boundary, mode: .plan, isCurrent: current)
            // Read-only calls still cross the executor's actual access, Git
            // and project rule gates; no fabricated user approval.
            let result = await scoped.execute(call)
            guard !Task.isCancelled, await current(), !Task.isCancelled else { return ToolCallSkipReason.cancelled.text }
            await MainActor.run { console?.store.log(sessionID: sessionID, "routed tool \(call.name) result \(result.count) chars") }
            return result
        }
    }
}
