import Foundation

import MyCoderCore
import MyCoderStorage
/// Project-less write gate for the real tool executor.
///
/// Input: one tool call requested by the model.
/// Output: nil when the tool may run, or the refusal text when the chat has no
/// project and the tool would change files.
///
/// Purpose: keep the main executor file inside the 600-line module budget
/// while the gate stays a separate, testable unit. The decision itself lives in
/// `ProjectlessWriteLogic`; this extension only adapts a tool call to it and
/// asks the host UI to create a project.
///
/// Dependencies: `ProjectlessWriteLogic`, `WebToolProtocolEmulator`, and the
/// `isProjectless` / `projectlessWritePrompt` properties of the executor.
extension ProjectWebToolExecutor {

    /// Asks the host to create a project when a projectless chat tries to
    /// change a file. Returns the refusal text, or nil when the tool may run.
    /// - Input: `call` — WebToolCall
    /// - Output: String?
    /// - What: Asks the host to create a project when a projectless chat tries to change a file. Returns the refusal text, or nil when the tool may run.
    /// - Dependencies: `WebToolCall`, `WebToolProtocolEmulator.canonicalized`, `WebEmulatedTool`, `WebToolProtocolEmulator.normalizedArguments`, `PlanWorkspacePath.isVirtual`, `ProjectlessWriteLogic.requiresProject`
    package func projectlessWriteRefusal(for call: WebToolCall) async -> String? {
        let canonical = WebToolProtocolEmulator.canonicalized(call)
        let tool = WebEmulatedTool(rawValue: canonical.name)
        let arguments = tool.map {
            WebToolProtocolEmulator.normalizedArguments(for: $0, from: canonical.arguments)
        } ?? canonical.arguments
        // Виртуальная plan-папка живёт в памяти чата: проект для неё не нужен,
        // диск она не трогает даже в чате без проекта.
        if PlanWorkspacePath.isVirtual(arguments["path"] ?? "") {
            return nil
        }
        // Авто-перенаправление plan-режима: redirected write/edit тоже идут
        // в память, а не на диск — prompting создания проекта не нужен
        // (иначе ход виснет на невидимом диалоге; live 2026-12-08).
        if planWorkspaceRedirect,
           let redirectPath = tool.flatMap({ WebToolProtocolEmulator.normalizedArguments(for: $0, from: canonical.arguments)["path"] }),
           redirectRelativePath(for: redirectPath) != nil,
           ProjectlessWriteLogic.requiresProject(toolName: call.name) {
            return nil
        }
        guard isProjectless, ProjectlessWriteLogic.requiresProject(toolName: call.name) else {
            return nil
        }
        let suggested = ProjectlessWriteLogic.suggestedProjectName(for: arguments["path"] ?? "")
        let created = await projectlessWritePrompt?(suggested)
        return ProjectlessWriteLogic.refusalMessage(createdProjectPath: created)
    }
}
