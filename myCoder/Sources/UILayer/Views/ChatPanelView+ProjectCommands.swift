import AppKit
import MyCoderCore
import MyCoderServices

extension ChatPanelView {
    /// - Input: an explicit /todo, /test or /verify command and its arguments.
    /// - Output: a local message in the initiating chat, without model delivery.
    /// - What: pin the project and chat before any background reads or prompts.
    /// - Dependencies: SessionProjectRootLogic, MessageStore, ProjectCommandChecks.
    @MainActor
    package func runProjectCommand(_ command: BuiltInSlashCommand, arguments: String) {
        guard [.test, .verify, .todo].contains(command) else { return }
        let ru = appState.appLanguage == .russian
        let selected = appState.selectedSession
        let root = SessionProjectRootLogic.resolve(
            sessionDirectory: selected?.directory, selectedWorkspacePath: appState.selectedWorkspace?.path)
        guard root.hasPrefix("/"), root != "/",
              messageStore.currentSessionID == nil || messageStore.currentSessionID == selected?.id else {
            appState.shellActionNotice = CommandActionCopy.project.text(ru)
            return
        }
        let input = "/\(command.rawValue)" + (arguments.isEmpty ? "" : " " + arguments)
        guard let chat = appState.prepareLocalSessionForSend(title: input) else { return }
        if messageStore.currentSessionID == nil { messageStore.currentSessionID = chat }
        if selected == nil { appState.selectedSession = appState.sessions.first { $0.id == chat } }
        let isTodo = command == .todo
        let verify = command == .verify
        guard let owner = commandPresentationOwner() else { return }
        messageStore.append(Message(role: .user, content: input), to: chat)
        let store = messageStore
        Task { @MainActor in
            guard presentsCommandResult(for: owner) else { return }
            let reply: String
            if isTodo {
                let report = await Task.detached(priority: .userInitiated) {
                    ProjectTodoSearch.scan(directory: root, filter: arguments)
                }.value
                let scope = CommandActionCopy.count.text(ru)
                let truncated = report.partial ? (CommandActionCopy.partial.text(ru)) : ""
                let summary = "TODO/FIXME · \(report.lines.count) · \(scope): \(report.files)\(truncated)"
                reply = ([summary] + report.lines).joined(separator: "\n")
            } else {
                reply = await runApprovedProjectChecks(
                    chat: chat, root: root, arguments: arguments, verify: verify, ru: ru, owner: owner)
            }
            guard presentsCommandResult(for: owner) else { return }
            store.append(Message(role: .assistant, content: reply, isFinished: true), to: chat)
        }
    }

    /// - Input: the owning session, project and presentation visit, selector, mode and UI language.
    /// - Output: bounded run output or an explicit reason no tests were started.
    /// - What: present the actual commands before execution and reject stale approvals.
    /// - Dependencies: SheetModalSupport, NSAlert, ProjectCommandChecks.
    @MainActor
    private func runApprovedProjectChecks(
        chat: String, root: String, arguments: String, verify: Bool, ru: Bool, owner: ComposerCommandPresentationOwner
    ) async -> String {
        let proposal = await Task.detached(priority: .userInitiated) {
            ProjectCommandChecks.prepare(directory: root, arguments: arguments, verify: verify)
        }.value
        let checks: ProjectCommandChecks
        switch proposal {
        case .noRunner:
            return CommandActionCopy.noRunner.text(ru)
        case .invalidSelector:
            return CommandActionCopy.invalid.text(ru)
        case .ready(let ready): checks = ready
        }
        let cancelled = CommandActionCopy.cancelled.text(ru)
        guard ownsProjectChecks(chat: chat, root: root, owner: owner) else { return cancelled }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = CommandActionCopy.approve.text(ru)
        alert.informativeText = ([checks.directory] + checks.commands).joined(separator: "\n\n")
        alert.addButton(withTitle: L.t(.locCancel))
        alert.addButton(withTitle: CommandActionCopy.run.text(ru))
        guard await SheetModalSupport.alert(alert, timeoutSeconds: 180) == .alertSecondButtonReturn,
              ownsProjectChecks(chat: chat, root: root, owner: owner) else { return cancelled }
        let progress = checks.commands.joined(separator: "\n")
        messageStore.append(Message(role: .assistant, content: L.t(.locRunning) + "\n" + progress,
                                    isFinished: true), to: chat)
        guard ownsProjectChecks(chat: chat, root: root, owner: owner) else { return cancelled }
        let output = await Task.detached(priority: .userInitiated) {
            checks.execute(approved: true)
        }.value
        return output ?? cancelled
    }

    /// - Input: the original chat, workspace root and exact mounted presentation.
    /// - Output: whether the active panel still owns the request.
    /// - What: prevent project switches or newly read-only tabs from launching tests.
    /// - Dependencies: AppState, MessageStore.
    @MainActor
    private func ownsProjectChecks(chat: String, root: String, owner: ComposerCommandPresentationOwner) -> Bool {
        presentsCommandResult(for: owner, requireActiveScene: true)
            && WorkspaceSceneSelectionScope.sameBytes(messageStore.currentSessionID, chat)
            && WorkspaceSceneSelectionScope.sameBytes(appState.selectedSession?.id, chat)
            && WorkspaceSceneSelectionScope.sameBytes(appState.toolWorkingDirectory(forSession: chat), root)
            && appState.canModifyWorkspaceChat(chat) && SubagentChatAccessLogic.canCompose(appState.selectedSession)
    }
}
