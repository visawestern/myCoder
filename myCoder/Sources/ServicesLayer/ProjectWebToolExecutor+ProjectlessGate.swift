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
    /// - Input: A validated call in a build turn with delegated approvals.
    /// - Output: Whether the host can request a destination for a first write.
    /// - What: The selected root still has to pass the physical edit checks.
    /// - Dependencies: Projectless selection hooks and the canonical tool name.
    func canDelegateFirstWrite(_ call: WebToolCall) -> Bool {
        isProjectless && projectlessWritePrompt != nil && projectlessWriteSelectionCurrent != nil
            && !planWorkspaceRedirect && ToolCallRepeatCache.canonicalTool(call) == .writeFile
    }

    /// - Input: one exclusive routed file and exact UTF-8 bytes.
    /// - Output: false without touching disk if the originating selection changed.
    /// - What: the last selection check, physical write and receipt are one synchronous actor step.
    /// - Dependencies: projectlessWriteSelectionCurrent, performFileOperation.
    @MainActor func writeSelectedFirstProjectFile(_ file: URL, content: String) throws -> Bool {
        let root = file.deletingLastPathComponent().path
        guard creatingFirstProjectFile, !Task.isCancelled, root.utf8.elementsEqual(projectRoot.utf8),
              projectlessWriteSelectionCurrent?(root) == true else { return false }
        try performFileOperation(operation: "write_file", fileURL: file, writtenUTF8: content)
        projectlessFirstWriteCompleted?(file)
        return true
    }

    /// Asks the host to create a project when a projectless chat tries to
    /// change a file. Returns the refusal text, or nil when the tool may run.
    /// - Input: `call` — WebToolCall
    /// - Output: String?
    /// - What: Asks the host to create a project when a projectless chat tries to change a file. Returns the refusal text, or nil when the tool may run.
    /// - Dependencies: `WebToolCall`, `WebToolProtocolEmulator.canonicalized`, `WebEmulatedTool`, `WebToolProtocolEmulator.normalizedArguments`, `PlanWorkspacePath.isVirtual`, `ProjectlessWriteLogic.requiresProject`
    func projectlessWriteOutcome(for call: WebToolCall, approved: Bool, decision: OrchestratorToolRisk? = nil,
                                 liveAccessLevel: (@MainActor () -> AccessLevel?)?) async -> AutomaticExecution? {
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
        // An unsatisfiable tool call must not open a folder picker or change chat ownership.
        guard tool == .writeFile, let path = arguments["path"], let content = arguments["content"],
              !path.isEmpty, !path.contains("/"), !path.hasPrefix("."), !path.hasPrefix("~"),
              !path.contains("\\"), !path.utf8.contains(0),
              !ProjectFileIndexLogic.isSecretFile(relativePath: path), !Task.isCancelled else {
            return .admissionRefused("error: projectless handoff only accepts creation of a new relative file in the selected root")
        }
        if let refusal = FileLengthGuardLogic.refusal(
            action: "write_file", path: path, content: content, singleFile: singleFileDeliverable
        ) {
            return .admissionRefused(refusal)
        }
        if let refusal = await legacyPhysicalOwnerRefusal() { return .cancelled(refusal) }
        let suggested = ProjectlessWriteLogic.suggestedProjectName(for: path)
        let created = await projectlessWritePrompt?(suggested)
        if let refusal = await legacyPhysicalOwnerRefusal() { return .cancelled(refusal) }
        guard let root = created, !root.isEmpty else {
            return .admissionRefused(ProjectlessWriteLogic.refusalMessage(createdProjectPath: nil))
        }
        guard root.hasPrefix("/"), root != "/", !Task.isCancelled else {
            return .admissionRefused("error: invalid or expired project folder selection")
        }
        var destination = self
        destination.projectRoot = root
        destination.isProjectless = false
        destination.projectSearchScope = nil
        destination.projectlessWritePrompt = nil
        destination.creatingFirstProjectFile = true
        destination.mcpRuntime = nil
        guard OrchestratorToolRisk.route(canonical, root: root, reviewedOutput: false) == .projectEdit else {
            return .admissionRefused("error: unsafe project file destination")
        }
        if approved {
            return .result(await destination.execute(call, userApproved: true))
        }
        return await destination.executeAutomatically(call, decision: decision, liveAccessLevel: liveAccessLevel)
    }
}
