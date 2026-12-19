import Foundation
import SwiftUI
import AppKit

/// Жизненный цикл чатов.
extension AppState {
    /// - Input: сообщения сервера.
    /// - Output: нет.
    /// - What: парсит шаги плана и обновляет currentSteps, если они есть.
    /// - Dependencies: `SessionPlanParser`.
    package func applySessionPlan(from serverMessages: [MimoMessageResponse]) {
        let steps = SessionPlanParser.steps(from: serverMessages)
        if !steps.isEmpty {
            currentSteps = steps
        }
    }

    /// - Input: workspace или nil.
    /// - Output: нет.
    /// - What: выбирает workspace, закрывает фазу прошлой сессии и начинает новую задачу.
    /// - Dependencies: `selectWorkspace`.
    package func startNewTask(in workspace: Workspace? = nil) {
        if let workspace {
            selectWorkspace(workspace)
        }
        // Фазу закрываем у сессии, которую покидаем (после nil её уже нет).
        let leavingSessionID = selectedSession?.id
        selectedSession = nil
        selectedTask = nil
        isLoading = false
        endGeneration(sessionID: leavingSessionID)
        currentSteps = []
        vcsChanges = []
        sessionGitTotals = SessionGitTotals(additions: 0, deletions: 0)
        showGoal = false
        inputFocusRequest += 1
    }

    /// Create the local project-scoped session required before the first user
    /// or assistant message is appended. Serve used to create its remote
    /// session later, which meant the earlier MessageStore.append calls saw a
    /// nil currentSessionID and silently skipped local persistence.
    @MainActor
    // MARK: - Standalone chats (no project)

    /// Synthetic workspace representing the sidebar "Chats" group: every
    /// conversation that does not belong to a real project directory.
    package var standaloneWorkspace: Workspace {
        Workspace(
            id: ChatSession.standaloneProjectKey,
            name: L.t("Chats"),
            path: ChatSession.standaloneProjectKey,
            tasks: []
        )
    }

    /// True when the app works without a project — a chat that is not tied to
    /// any project folder.
    package var isProjectlessMode: Bool {
        ProjectlessWorkspaceLogic.isProjectless(selectedWorkspace)
    }

    /// Working directory of the open chat: the project folder for a project
    /// chat, the home folder for a project-less one. Every tool call, shell
    /// command and file read is resolved against it.
    package var toolWorkingDirectory: String {
        ProjectlessWorkspaceLogic.workingDirectory(
            sessionDirectory: selectedSession?.directory,
            workspacePath: selectedWorkspace?.path
        )
    }

    /// Рабочая папка инструментов для конкретного чата.
    ///
    /// - Input: id чата хода (nil — видимый чат).
    /// - Output: папка проекта этого чата; для чата без проекта — домашняя
    ///   папка; неизвестный чат — папка видимого чата.
    /// - What: C2/T7 (ревью 2026-12-13). Ход из очереди или фоновый ход
    ///   брал `toolWorkingDirectory` ВИДИМОГО чата: пока пользователь
    ///   смотрел другой проект, команды и правки модели шли в чужую папку.
    /// - Dependencies: `sessions`, `ProjectlessWorkspaceLogic`.
    package func toolWorkingDirectory(forSession sessionID: String?) -> String {
        guard let sessionID, !sessionID.isEmpty,
              let session = sessions.first(where: { $0.id == sessionID }) else {
            return toolWorkingDirectory
        }
        return ProjectlessWorkspaceLogic.workingDirectory(
            sessionDirectory: session.directory,
            workspacePath: session.id == selectedSession?.id ? selectedWorkspace?.path : nil
        )
    }

    /// Цель конкретного чата.
    ///
    /// - Input: id чата хода (nil — видимый чат).
    /// - Output: цель этого чата или nil.
    /// - What: C2 (ревью 2026-12-13) — фоновый ход видел цель видимого чата.
    /// - Dependencies: `sessions`.
    package func sessionGoal(forSession sessionID: String?) -> String? {
        guard let sessionID, !sessionID.isEmpty,
              let session = sessions.first(where: { $0.id == sessionID }) else {
            return currentSessionGoal
        }
        return session.sessionGoal
    }

    /// Switch to the "no project" mode: chats are not tied to a project folder.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Switch to the "no project" mode: chats are not tied to a project folder.
    /// - Dependencies: нет
    package func selectNoProject() {
        selectWorkspace(standaloneWorkspace)
    }

    /// Start a new chat without a project.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Start a new chat without a project.
    /// - Dependencies: нет
    package func startProjectlessTask() {
        selectNoProject()
        startNewTask(in: standaloneWorkspace)
    }

    /// Conversations that belong to no workspace (audit 2026-09-08). New
    /// standalone chats carry the reserved directory key; legacy in-flight
    /// API chats (temp directory, never persisted) match the "no workspace"
    /// branch so they remain visible until the app restarts.
    package var standaloneSessions: [ChatSession] {
        sessions
            .filter { session in
                if session.directory == ChatSession.standaloneProjectKey { return true }
                return !workspaces.contains { session.belongs(to: $0) }
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Create a persisted chat that BELONGS to the open project.
    ///
    /// `/api/send` without a chatId used to always create a standalone chat,
    /// so an open project was ignored and the model was told its working
    /// directory was the home folder while the context pack listed project
    /// files (live run 2026-11-03). The chat now carries the project directory,
    /// so `toolWorkingDirectory` resolves to the project and the system prompt
    /// reports the real `cwd`.
    @MainActor
    @discardableResult
    /// - Input: `workspace` — Workspace, `title` — String
    /// - Output: ChatSession
    /// - What: Create a persisted chat that BELONGS to the open project.
    /// - Dependencies: `Workspace`, `ChatSession`, `ChatTitleLogic.title`, `MyCoderAPIServer.appendLog`
    package func createProjectSession(in workspace: Workspace, title: String) -> ChatSession {
        let sessionID = UUID().uuidString
        let sessionTitle = ChatTitleLogic.title(for: title, existingTitles: sessions.map(\.title))
        databaseBridge.createSession(
            id: sessionID,
            projectId: workspace.id,
            title: sessionTitle,
            directory: workspace.path,
            branch: nil,
            agentMode: agentMode.rawValue,
            modelId: selectedModel.isEmpty ? nil : selectedModel,
            providerId: selectedProviderID.isEmpty ? nil : selectedProviderID
        )
        databaseBridge.setSessionContextMode(sessionId: sessionID, modeRaw: contextMode.rawValue)
        let session = ChatSession(
            id: sessionID,
            title: sessionTitle,
            directory: workspace.path,
            modelID: selectedModel.isEmpty ? nil : selectedModel,
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            contextModeRaw: contextMode.rawValue
        )
        if !sessions.contains(where: { $0.id == sessionID }) {
            sessions.insert(session, at: 0)
        }
        registerSessionInSidebar(session)
        MyCoderAPIServer.appendLog(
            "📝 createProjectSession: id=\(sessionID), dir=\(workspace.path), title=\(sessionTitle)"
        )
        return session
    }

    /// Create a persisted standalone chat: stored in the global database
    /// under the reserved `standalone` project key, inserted into the
    /// in-memory list, NOT selected (caller decides).
    @MainActor
    @discardableResult
    /// - Input: `title` — String
    /// - Output: ChatSession
    /// - What: Create a persisted standalone chat: stored in the global database under the reserved `standalone` project key, inserted into the in-memory list, NOT selected (caller decides).
    /// - Dependencies: `ChatSession`, `ChatTitleLogic.title`, `ChatSession.standaloneProjectKey`, `MyCoderAPIServer.appendLog`
    package func createStandaloneSession(title: String) -> ChatSession {
        let sessionID = UUID().uuidString
        let sessionTitle = ChatTitleLogic.title(for: title, existingTitles: sessions.map(\.title))
        databaseBridge.createSession(
            id: sessionID,
            projectId: ChatSession.standaloneProjectKey,
            title: sessionTitle,
            directory: ChatSession.standaloneProjectKey,
            branch: nil,
            agentMode: agentMode.rawValue,
            modelId: selectedModel.isEmpty ? nil : selectedModel,
            providerId: selectedProviderID.isEmpty ? nil : selectedProviderID
        )
        databaseBridge.setSessionContextMode(sessionId: sessionID, modeRaw: contextMode.rawValue)
        let session = ChatSession(
            id: sessionID,
            title: sessionTitle,
            directory: ChatSession.standaloneProjectKey,
            modelID: selectedModel.isEmpty ? nil : selectedModel,
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            contextModeRaw: contextMode.rawValue
        )
        if !sessions.contains(where: { $0.id == sessionID }) {
            sessions.insert(session, at: 0)
        }
        registerSessionInSidebar(session)
        MyCoderAPIServer.appendLog("📝 createStandaloneSession: id=\(sessionID), title=\(sessionTitle)")
        return session
    }

    /// Put a chat into the sidebar caches so a freshly created chat shows up
    /// right away.
    ///
    /// The sidebar keeps its own per-project cache; a chat that only lands in
    /// the in-memory list stays invisible there until the project is reloaded
    /// — which is why a new chat could not be found in the list.
    @MainActor
    /// - Input: `session` — ChatSession
    /// - Output: нет
    /// - What: Put a chat into the sidebar caches so a freshly created chat shows up right away.
    /// - Dependencies: `ChatSession`
    package func registerSessionInSidebar(_ session: ChatSession) {
        if let workspace = workspaces.first(where: { session.belongs(to: $0) }) {
            var projectSessions = sidebarProjectSessions[workspace.id] ?? []
            projectSessions.removeAll { $0.id == session.id }
            projectSessions.insert(session, at: 0)
            sidebarProjectSessions[workspace.id] = projectSessions
            return
        }
        var projectless = sidebarProjectlessSessions
        projectless.removeAll { $0.id == session.id }
        projectless.insert(session, at: 0)
        sidebarProjectlessSessions = projectless
    }

    /// Drop a deleted/archived chat from every in-memory list the sidebar
    /// renders. Deleting used to touch `sessions` only, leaving the sidebar's
    /// own caches holding rows whose history no longer existed — clicking one
    /// opened an empty chat.
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Drop a deleted/archived chat from every in-memory list the sidebar renders. Deleting used to touch `sessions` only, leaving the sidebar's own caches holding rows whose history no longer existed — clicking one opened an empty chat.
    /// - Dependencies: `SidebarSessionRemovalLogic.removing`, `SidebarPinID.chat`
    package func removeSessionFromInMemoryState(id: String) {
        sessions = SidebarSessionRemovalLogic.removing(id: id, from: sessions)
        sidebarProjectSessions = SidebarSessionRemovalLogic.removing(
            id: id,
            from: sidebarProjectSessions
        )
        sidebarProjectlessSessions = SidebarSessionRemovalLogic.removing(
            id: id,
            from: sidebarProjectlessSessions
        )
        pinnedSidebarItemIDs.remove(SidebarPinID.chat(id))
        // Вкладка удалённого чата закрывается сразу, а не при клике по ней.
        dropChatTab(id: id)
        forgetWizardChat(id: id)
        streamingSessionIDs.remove(id)
        if selectedSession?.id == id {
            selectedSession = nil
        }
        if messageFocusRequest?.sessionID == id {
            messageFocusRequest = nil
        }
    }

    /// Resolve a chat for notification/deep-link navigation, materializing it
    /// from a sidebar cache or the database when it is not in `sessions`.
    @MainActor
    /// - Input: `id` — String
    /// - Output: ChatSession?
    /// - What: Resolve a chat for notification/deep-link navigation, materializing it from a sidebar cache or the database when it is not in `sessions`.
    /// - Dependencies: `ChatSession`
    package func sessionForNavigation(id: String) -> ChatSession? {
        if let session = sessions.first(where: { $0.id == id }) {
            return session
        }
        if let cached = sidebarKnownSessions.first(where: { $0.id == id }) {
            return cached
        }
        return materializeSessionFromDatabase(id: id)
    }

}
