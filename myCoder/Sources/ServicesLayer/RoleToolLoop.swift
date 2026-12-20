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
    package var maxIterations: Int = 6

    package init(role: ModelRole, allowedTools: Set<String>, maxIterations: Int = 6) {
        self.role = role
        self.allowedTools = allowedTools
        self.maxIterations = maxIterations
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
        guard !contractText.isEmpty else { return try await send(baseInput) }
        let transport = RolePromptTransport(
            basePrompt: [baseInput, contractText].joined(separator: "\n\n"),
            maxRounds: maxIterations,
            send: send
        )
        let engine = TurnEngine(
            transport: transport,
            executor: RoleToolExecutor(allowedTools: allowedTools, role: role, execute: execute),
            approvals: RoleAutoApproval()
        )
        do {
            try await engine.run(
                TurnRequest(messages: [DirectChatMessage(role: "user", content: baseInput)],
                            model: role.rawValue),
                maxIterations: maxIterations + 1
            ) { _ in }
        } catch let error as CancellationError {
            throw error
        }
        guard let final = await transport.finalResult() else { throw CancellationError() }
        return final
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

/// Транспорт роли для `TurnEngine`: один текстовый запрос `send` превращается
/// в события, текстовые tool-блоки нормализуются в нативные вызовы, usage и
/// сырые ответы копятся здесь же (книга, п. 3.1).
private actor RolePromptTransport: ChatTransport {
    let basePrompt: String
    let maxRounds: Int
    let send: RoleToolLoop.Send
    private var rounds = 0
    private var totals = ModelRoleUsage(inputTokens: 0, outputTokens: 0)
    private var raw: [String] = []
    private var last: ModelRoleResult?

    init(basePrompt: String, maxRounds: Int, send: @escaping RoleToolLoop.Send) {
        self.basePrompt = basePrompt
        self.maxRounds = maxRounds
        self.send = send
    }

    /// - Input: запрос шага (история сообщений).
    /// - Output: поток событий транспорта.
    /// - What: делает один текстовый запрос send, копит usage/сырые ответы,
    ///   нормализует tool-блоки в нативные вызовы (кроме последнего раунда).
    /// - Dependencies: `send`, `render`, `WebToolProtocolEmulator`, `TransportToolCalls`.
    func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        rounds += 1
        let round = rounds
        var prompt = render(request.messages)
        if round > maxRounds {
            prompt += "\n\nTool budget is used up. Answer now from the evidence above, without tool blocks."
        }
        let result = try await send(prompt)
        totals = RoleToolLoop.adding(result.usage, to: totals)
        raw.append(contentsOf: result.rawResponses ?? [])
        last = result
        var events: [TransportEvent] = [.text(result.text)]
        if let reasoning = result.reasoning, !reasoning.isEmpty {
            events.append(.reasoning(reasoning))
        }
        // Одно правило разбора для всех транспортов (книга, п. 2.1, 2.2).
        if round <= maxRounds, !WebToolProtocolEmulator.isFinalResponse(result.text) {
            for call in TransportToolCalls.resolve(native: [], content: result.text, finishReason: "stop") {
                events.append(.toolCall(call))
            }
        }
        events.append(.finish(reason: round <= maxRounds ? "tool_calls" : "stop"))
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    /// - Input: нет.
    /// - Output: последний ответ роли с суммой usage и сырыми ответами (nil —
    ///   ни одного раунда не было).
    /// - What: видимый текст, а если его нет — сырой ответ.
    /// - Dependencies: `ToolProtocolStripping`.
    func finalResult() -> ModelRoleResult? {
        guard let last else { return nil }
        let visible = ToolProtocolStripping.visibleText(from: last.text)
        return ModelRoleResult(
            text: visible.isEmpty ? last.text : visible,
            reasoning: last.reasoning,
            usage: totals,
            rawResponses: raw.isEmpty ? nil : raw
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
    /// - Input: корень проекта, id чата, журнал его окружения и сервисы
    ///   инструментов приложения.
    /// - Output: замыкание «вызов → результат» для `RoleToolLoop`.
    /// - What: чтение внутри проекта; путь вне проекта — отказ текстом.
    /// - Dependencies: `ProjectWebToolExecutor`, `WebToolAccessGate.outOfProjectPath`.
    package static func make(projectRoot: String, sessionID: String?, console: ChatConsole? = nil,
                             services: ToolRuntimeServices) -> RoleToolLoop.Execute {
        let executor = ProjectWebToolExecutor(
            projectRoot: projectRoot, sessionId: sessionID, accessLevel: .fullAccess, console: console,
            services: services)
        return { call in
            if let sessionID {
                await MainActor.run {
                    let store = console?.store ?? GenerationLogStore.shared
                    store.log(sessionID: sessionID, "routed tool \(call.name) start")
                }
            }
            if let outside = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: projectRoot) {
                return "denied: \(outside) is outside the project. Router roles only read inside the project."
            }
            let result = await executor.execute(call, userApproved: true)
            if let sessionID {
                await MainActor.run {
                    let store = console?.store ?? GenerationLogStore.shared
                    store.log(sessionID: sessionID, "routed tool \(call.name) result \(result.count) chars")
                }
            }
            return result
        }
    }
}
