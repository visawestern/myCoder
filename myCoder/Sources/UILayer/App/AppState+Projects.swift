import Foundation
import SwiftUI
import AppKit

/// Создание проектов и мастер спецификации.
extension AppState {
    
    /// - Input: local directory and optional branch.
    /// - Output: the opened project or nil on a failed write.
    /// - What: persist the project before selection can trigger indexing or a new chat.
    /// - Dependencies: registerWorkspace.
    @discardableResult
    package func addWorkspace(path: String, branch: String? = nil) -> Workspace? {
        registerWorkspace(path: path, branch: branch, newProjectName: nil)
    }

    /// - Input: the name and directory of a new project.
    /// - Output: the workspace, or nil without dismissing the sheet on failure.
    /// - What: discard an old wizard draft only after successful creation.
    /// - Dependencies: registerWorkspace.
    @discardableResult
    package func createNewProject(name: String, path: String) -> Workspace? {
        registerWorkspace(path: path, branch: nil, newProjectName: name)
    }

    /// - Input: directory, branch and an optional explicit new-project name.
    /// - Output: the local selection backed by the shared registry.
    /// - What: use one write for creation and avoid showing a phantom folder to just one window.
    /// - Dependencies: ProjectIdentityLogic, createOrUpdateProject, selectWorkspace.
    private func registerWorkspace(path: String, branch: String?, newProjectName: String?) -> Workspace? {
        let normalized = ChatSession.normalizedPath(path)
        let index = workspaces.firstIndex { ChatSession.normalizedPath($0.path) == normalized }
        // A sibling may have created or renamed the folder since this sidebar was refreshed.
        let stored = databaseBridge.loadProjectsIfAvailable()?.first { ChatSession.normalizedPath($0.path) == normalized }
        let local = index.map { workspaces[$0] }
        var workspace = stored ?? local ?? Workspace(
            id: ProjectIdentityLogic.projectID(for: normalized),
            name: (normalized as NSString).lastPathComponent,
            path: normalized, branch: branch, tasks: [])
        if let newProjectName { workspace.name = newProjectName }
        if let local, local.id == workspace.id { workspace.tasks = local.tasks }
        guard createOrUpdateProject(id: workspace.id, name: workspace.name,
                                    path: normalized, gitBranch: workspace.branch) else { return nil }
        if newProjectName != nil {
            databaseBridge.clearSpecWizardDraft(projectPath: normalized)
            uiServices.specWizard.evict(projectPath: normalized)
        }
        if let index { workspaces[index] = workspace } else { workspaces.append(workspace) }
        selectWorkspace(workspace)
        return workspace
    }

    // MARK: - Spec wizard entry

    /// A wizard draft stored in the project database re-opens the wizard when
    /// the project is selected again (including after an app restart). Forced
    /// or completed drafts never block chat.
    /// - Input: `workspace` — Workspace
    /// - Output: scheduled restoration, or nil for the standalone workspace.
    /// - What: A wizard draft stored in the project database re-opens the wizard when the project is selected again (including after an app restart). Forced or completed drafts never block chat.
    /// - Dependencies: `Workspace`, `ChatSession.standaloneProjectKey`, `ChatSession.normalizedPath`, `WizardChatLinkStore.links`
    @discardableResult
    package func restoreSpecWizardGate(for workspace: Workspace) -> Task<Void, Never>? {
        guard workspace.id != ChatSession.standaloneProjectKey else { return nil }
        let path = ChatSession.normalizedPath(workspace.path)
        return Task { @MainActor in
            guard !self.dismissedSpecWizardPaths.contains(path) else { return }
            guard let draft = databaseBridge.loadSpecWizardDraft(projectPath: path) else { return }
            guard self.selectedWorkspace.map({ ChatSession.normalizedPath($0.path) }) == path else { return }
            // Визард со своим чатом показывается только в этом чате
            // (selectSession); здесь — лишь старые визарды без чата, и только
            // на стартовом экране проекта.
            guard WizardChatLinkStore.links(defaults: self.defaults)[path] == nil else { return }
            if draft.status == .draft {
                self.presentSpecWizard(path: path, over: nil)
            } else if self.activeSpecWizardProjectPath == path {
                self.activeSpecWizardProjectPath = nil
                self.specWizardHostSessionID = nil
            }
        }
    }

    /// - Input: `mode`.
    /// - Output: нет.
    /// - What: запоминает режим и открывает шит создания проекта.
    /// - Dependencies: `showProjectCreation`, `projectCreationMode`.
    package func beginProjectCreation(mode: ProjectCreationMode) {
        projectCreationMode = mode
        showProjectCreation = true
    }

    /// - Input: the project shown in this window's title bar.
    /// - Output: true only for an existing task board in this window's store.
    /// - What: ignores a stale header or a same-path draft in another window.
    /// - Dependencies: selectedWorkspace, databaseBridge.loadSpecWizardDraft.
    package func canOpenProjectTasks(for workspace: Workspace) -> Bool {
        guard let selectedWorkspace, selectedWorkspace.id == workspace.id,
              selectedWorkspace.id != ChatSession.standaloneProjectKey,
              !workspace.path.isEmpty else { return false }
        let path = ChatSession.normalizedPath(workspace.path)
        guard ChatSession.normalizedPath(selectedWorkspace.path) == path else { return false }
        return databaseBridge.loadSpecWizardDraft(projectPath: path) != nil
    }

    /// - Input: the project from the clicked title-bar control.
    /// - Output: true if that window opened its own existing task board.
    /// - What: revalidates the draft and selection before navigating.
    /// - Dependencies: canOpenProjectTasks, openSpecWizard.
    @discardableResult
    package func openProjectTasks(for workspace: Workspace) -> Bool {
        guard canOpenProjectTasks(for: workspace) else { return false }
        openSpecWizard(for: workspace.path)
        return true
    }

    /// Явно открывает визард (доску задач) проекта.
    ///
    /// - Input: путь проекта.
    /// - Output: нет.
    /// - What: у незаконченного визарда со своим чатом — переходит в этот чат
    ///   (визард живёт там); иначе открывает визард поверх текущего экрана до
    ///   следующего перехода.
    /// - Dependencies: `unfinishedWizardChats`, `sessionForNavigation`,
    ///   `selectSession`, `presentSpecWizard`.
    package func openSpecWizard(for projectPath: String) {
        let path = ChatSession.normalizedPath(projectPath)
        dismissedSpecWizardPaths.remove(path)
        if let chatID = unfinishedWizardChats[path], selectedSession?.id != chatID,
           let chat = sessionForNavigation(id: chatID) {
            selectSession(chat)
        }
        presentSpecWizard(path: path, over: selectedSession?.id)
    }

    /// Creates a dedicated chat for the next runnable task, links it to the
    /// node, and queues the coder prompt. The prompt is sent by ChatPanelView
    /// after the new chat's history has loaded, so it cannot race the load and
    /// disappear. Returns nil (and leaves the node pending) on failure.
    @MainActor
    @discardableResult
    /// - Input: `wizard` — SpecWizardSession, `node` — ProjectSpecNode
    /// - Output: ChatSession?
    /// - What: Creates a dedicated chat for the next runnable task, links it to the node, and queues the coder prompt. The prompt is sent by ChatPanelView after the new chat's history has loaded, so it cannot race the load and disappear. Returns nil (and leaves the node pending) on failure.
    /// - Dependencies: `SpecWizardSession`, `ProjectSpecNode`, `ChatSession`, `ChatSession.normalizedPath`, `Project`, `Could`
    package func startSpecNodeCoding(wizard: SpecWizardSession, node: ProjectSpecNode) -> ChatSession? {
        let path = ChatSession.normalizedPath(wizard.projectPath)
        guard let workspace = workspaces.first(where: {
            ChatSession.normalizedPath($0.path) == path
        }) else {
            wizard.errorMessage = "Project workspace not found"
            return nil
        }
        if selectedWorkspace?.id != workspace.id {
            selectWorkspace(workspace)
        }
        let title = "\(node.externalKey) · \(node.title)"
        guard let sessionID = createLocalSessionForSend(title: title) else {
            wizard.errorMessage = "Could not create a coding chat"
            return nil
        }
        guard let prompt = wizard.startCoding(nodeID: node.id, sessionID: sessionID),
              let chat = sessions.first(where: { $0.id == sessionID }) else {
            _ = databaseBridge.deleteSession(id: sessionID)
            sessions.removeAll { $0.id == sessionID }
            return nil
        }
        selectSession(chat)
        if wizard.draft.status == .draft {
            // Starting a task means the plan is accepted; keep the finished
            // project from re-gating chat after a relaunch.
            _ = wizard.finishWizard(forced: false)
        }
        pendingSpecNodePrompt = PendingSpecNodePrompt(
            id: UUID().uuidString,
            sessionID: sessionID,
            text: prompt
        )
        finishSpecWizard(for: wizard.projectPath)
        return chat
    }

    /// Reopens the chat linked to a task. Returns nil when the task was never
    /// started or its chat no longer exists.
    @MainActor
    @discardableResult
    /// - Input: `wizard` — SpecWizardSession, `nodeID` — String
    /// - Output: ChatSession?
    /// - What: Reopens the chat linked to a task. Returns nil when the task was never started or its chat no longer exists.
    /// - Dependencies: `SpecWizardSession`, `ChatSession`, `Coding`, `ChatSession.normalizedPath`
    package func openSpecNodeChat(wizard: SpecWizardSession, nodeID: String) -> ChatSession? {
        guard let link = wizard.nodeSessions(for: nodeID).last else {
            wizard.errorMessage = "Coding chat not found"
            return nil
        }
        let path = ChatSession.normalizedPath(wizard.projectPath)
        let stored = databaseBridge.loadSessions(projectId: path)
            .first(where: { $0.id == link.sessionID })
        guard let chat = sessions.first(where: { $0.id == link.sessionID })
                ?? stored
                ?? materializeSessionFromDatabase(id: link.sessionID) else {
            wizard.errorMessage = "Coding chat not found"
            return nil
        }
        selectSession(chat)
        finishSpecWizard(for: wizard.projectPath)
        return chat
    }

    /// - Input: путь проекта.
    /// - Output: нет.
    /// - What: помечает визард dismissed и сбрасывает активный хост сессии.
    /// - Dependencies: `dismissedSpecWizardPaths`, `activeSpecWizardProjectPath`, `specWizardHostSessionID`.
    package func finishSpecWizard(for projectPath: String) {
        let path = ChatSession.normalizedPath(projectPath)
        dismissedSpecWizardPaths.insert(path)
        if activeSpecWizardProjectPath == path {
            activeSpecWizardProjectPath = nil
            specWizardHostSessionID = nil
        }
        // Визард завершён: связь с чатом и пометка на вкладке снимаются,
        // чат остаётся обычным чатом проекта.
        WizardChatLinkStore.remove(projectPath: path, defaults: defaults)
        unfinishedWizardChats[path] = nil
    }
}
