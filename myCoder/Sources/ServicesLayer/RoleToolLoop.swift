import Foundation

import MyCoderCore
import MyCoderStorage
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
    /// - What: каждый круг — запрос с журналом результатов; чужие инструменты
    ///   отклоняются текстом, не исполняясь; после лимита — последний запрос
    ///   «ответь без инструментов».
    /// - Dependencies: `WebToolProtocolEmulator`, `ToolProtocolStripping`.
    package func run(baseInput: String, send: Send, execute: Execute) async throws -> ModelRoleResult {
        let contractText = contract()
        guard !contractText.isEmpty else { return try await send(baseInput) }
        var transcript: [String] = []
        var totals = ModelRoleUsage(inputTokens: 0, outputTokens: 0)
        var raw: [String] = []
        for iteration in 0...maxIterations {
            try Task.checkCancellation()
            let lastRound = iteration == maxIterations
            var sections = [baseInput, contractText]
            sections.append(contentsOf: transcript)
            if lastRound {
                sections.append("Tool budget is used up. Answer now from the evidence above, without tool blocks.")
            }
            let result = try await send(sections.joined(separator: "\n\n"))
            totals = Self.adding(result.usage, to: totals)
            raw.append(contentsOf: result.rawResponses ?? [])
            let calls = WebToolProtocolEmulator.parseToolCalls(from: result.text)
            if calls.isEmpty || lastRound || WebToolProtocolEmulator.isFinalResponse(result.text) {
                let visible = ToolProtocolStripping.visibleText(from: result.text)
                return ModelRoleResult(
                    text: visible.isEmpty ? result.text : visible,
                    reasoning: result.reasoning,
                    usage: totals,
                    rawResponses: raw.isEmpty ? nil : raw
                )
            }
            var results = ""
            for call in calls {
                let name = WebToolProtocolEmulator.canonicalized(call).name
                let output = allowedTools.contains(name)
                    ? await execute(call)
                    : "denied: \(call.name) is not available to the \(role.displayName) role. It only reads; the executor makes changes."
                results += WebToolProtocolEmulator.formatToolResult(name: call.name, result: output) + "\n"
            }
            transcript.append("Your previous step:\n\(result.text)\n\nTool results:\n\(results)")
        }
        throw CancellationError()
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

/// Real executor for a role's read-only calls: the project's own tool
/// executor, fenced to the project folder (a role runs without a user card,
/// so it may never reach a path the chat would have to ask about).
package enum RoleToolExecutorFactory {
    /// - Input: корень проекта, id чата.
    /// - Output: замыкание «вызов → результат» для `RoleToolLoop`.
    /// - What: чтение внутри проекта; путь вне проекта — отказ текстом.
    /// - Dependencies: `ProjectWebToolExecutor`, `WebToolAccessGate.outOfProjectPath`.
    package static func make(projectRoot: String, sessionID: String?) -> RoleToolLoop.Execute {
        let executor = ProjectWebToolExecutor(projectRoot: projectRoot, sessionId: sessionID, accessLevel: .fullAccess)
        return { call in
            if let sessionID {
                await MainActor.run {
                    GenerationLogStore.shared.log(
                        sessionID: sessionID, "routed tool \(call.name) start")
                }
            }
            if let outside = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: projectRoot) {
                return "denied: \(outside) is outside the project. Router roles only read inside the project."
            }
            let result = await executor.execute(call, userApproved: true)
            if let sessionID {
                await MainActor.run {
                    GenerationLogStore.shared.log(
                        sessionID: sessionID,
                        "routed tool \(call.name) result \(result.count) chars")
                }
            }
            return result
        }
    }
}
