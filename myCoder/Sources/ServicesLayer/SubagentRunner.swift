import Foundation

import MyCoderCore
import MyCoderStorage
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

    package static let maxToolIterations = 6
    package static let maxTitleLength = 60

    /// Where the sub-agent model call goes. Mirrors the parent chat's send
    /// route so the child runs on the same provider the user selected.
    package enum Transport {
        case openAICompatible(baseURL: URL, apiKey: String, model: String)
        case unsupported(reason: String)
    }

    package struct Context {
        package let parentSessionID: String
        package let projectKey: String
        package let directory: String
        package let projectRoot: String
        package let transport: Transport
        /// Extra instructions appended to the sub-agent system prompt. Empty
        /// for legacy callers; the orchestrator fills them per task.
        package var directives: [String] = []
        /// Tools this child may run on its own. Defaults to the read-only set.
        package var allowedTools: Set<String> = SubagentRunner.readOnlyTools
        /// Isolated worktree this child works in. Nil = the project itself;
        /// when set, the executor refuses every path outside it.
        package var workingRoot: String? = nil

        package init(parentSessionID: String, projectKey: String, directory: String, projectRoot: String, transport: Transport, directives: [String] = [], allowedTools: Set<String> = SubagentRunner.readOnlyTools, workingRoot: String? = nil) {
            self.parentSessionID = parentSessionID
            self.projectKey = projectKey
            self.directory = directory
            self.projectRoot = projectRoot
            self.transport = transport
            self.directives = directives
            self.allowedTools = allowedTools
            self.workingRoot = workingRoot
        }

    }

    package static func title(for description: String) -> String {
        let cleaned = description
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxTitleLength else {
            return cleaned.isEmpty ? "Sub-agent" : cleaned
        }
        return String(cleaned.prefix(maxTitleLength - 1)) + "…"
    }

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
        let basePrompt = HarnessPromptQuality.subagentSystem(description: description)
        let systemPrompt = context.directives.isEmpty
            ? basePrompt
            : basePrompt + "\n\n" + context.directives.joined(separator: "\n")

        var conversation: [Message] = [
            Message(role: .system, content: systemPrompt),
            Message(role: .user, content: prompt)
        ]
        let boundaryRoot = context.workingRoot ?? context.projectRoot
        var executor = ProjectWebToolExecutor(
            projectRoot: boundaryRoot,
            accessLevel: .fullAccess
        )
        executor.automaticDiagnostics = true
        // A worker in an isolated worktree may only touch that worktree.
        executor.workerWorktreeRoot = context.workingRoot
        var finalText = ""
        var failed = false

        for _ in 0..<maxToolIterations {
            let response: String
            do {
                response = try await callModel(conversation: conversation, context: context)
            } catch {
                finalText = "error: \(error.localizedDescription)"
                failed = true
                break
            }
            DatabaseBridge.shared.saveMessage(
                Message(role: .assistant, content: response),
                sessionId: child.id
            )
            NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
            finalText = response
            let calls = WebToolProtocolEmulator.parseToolCalls(from: response)
            if calls.isEmpty || WebToolProtocolEmulator.isFinalResponse(response) {
                break
            }
            var resultsBlock = ""
            for call in calls {
                let result: String
                let canonicalName = WebToolProtocolEmulator.canonicalized(call).name
                if !context.allowedTools.contains(canonicalName) {
                    result = "denied: \(call.name) may not run inside a sub-agent. Ask the parent agent to perform changes; report what you found instead."
                } else if let outside = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: boundaryRoot) {
                    // The child runs pre-approved, so it must never reach a
                    // path the parent could only touch after the user's
                    // verdict (audit 2026-12-11, F07).
                    result = "denied: \(outside) is outside the project. A sub-agent may only read inside the project; ask the parent agent."
                } else {
                    result = await executor.execute(call, userApproved: true)
                }
                resultsBlock += WebToolProtocolEmulator.formatToolResult(
                    name: call.name, result: result
                ) + "\n"
            }
            conversation.append(Message(role: .assistant, content: response))
            conversation.append(Message(role: .user, content: resultsBlock))
        }

        DatabaseBridge.shared.setSubagentStatus(
            sessionID: child.id,
            status: failed ? SubagentRunner.statusFailed : SubagentRunner.statusDone
        )
        NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
        return (finalText, failed)
    }

    /// - Input: `description`, `prompt`, `context` — как у `makeChild/runChild`.
    /// - Output: финальный текст субагента.
    /// - What: прежний синхронный путь (`makeChild` + `runChild`), поведение
    ///   для существующих вызывающих не меняется.
    /// - Dependencies: `makeChild`, `runChild`.
    package static func launch(description: String, prompt: String, context: Context) async -> String {
        let child = makeChild(description: description, prompt: prompt, context: context)
        return await runChild(child, description: description, prompt: prompt, context: context).text
    }

    package static func roleName(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

    private static func callModel(conversation: [Message], context: Context) async throws -> String {
        switch context.transport {
        case .openAICompatible(let baseURL, let apiKey, let model):
            let result = try await DirectChatClient.send(
                baseURL: baseURL.absoluteString,
                apiKey: apiKey,
                model: model,
                messages: conversation.map { message in
                    DirectChatMessage(role: SubagentRunner.roleName(message.role), content: message.content)
                },
                parameters: ModelCallParameters()
            )
            return result.content
        case .unsupported(let reason):
            return "error: \(reason)"
        }
    }
}

extension Notification.Name {
    package static let subagentSessionChanged = Notification.Name("com.mycoder.subagentSessionChanged")
}
