import Foundation
import SwiftUI
import AppKit

/// Шаги задачи по чатам.
extension AppState {
    /// Execution steps of the SELECTED chat.
    package var currentSteps: [TaskStep] {
        get { steps(for: selectedSession?.id) }
        set { setSteps(newValue, for: selectedSession?.id) }
    }

    /// Store execution steps for one chat and persist them.
    ///
    /// Вход: `steps` — шаги плана; `sessionID` — чат, которому они
    /// принадлежат.
    /// Выход: нет.
    /// Зависимости: `ContextSessionStatusLogic.key`, `DatabaseBridge` —
    /// шаги переживают перезапуск приложения.
    /// - Input: `steps` — [TaskStep], `sessionID` — String?
    /// - Output: нет
    /// - What: Store execution steps for one chat and persist them.
    /// - Dependencies: `TaskStep`, `ContextSessionStatusLogic.key`
    package func setSteps(_ steps: [TaskStep], for sessionID: String?) {
        let key = ContextSessionStatusLogic.key(sessionID)
        guard !key.isEmpty else { return }
        stepsBySessionID[key] = steps
        databaseBridge.setSessionSteps(sessionId: key, steps: steps)
    }

    /// Execution steps of one chat, whether selected or not.
    ///
    /// Вход: `sessionID` — id чата.
    /// Выход: шаги этого чата или пустой массив; при первом обращении после
    /// запуска читаются из базы программы и кешируются.
    /// Зависимости: `ContextSessionStatusLogic.key`, `DatabaseBridge`.
    /// - Input: `sessionID` — String?
    /// - Output: [TaskStep]
    /// - What: Execution steps of one chat, whether selected or not.
    /// - Dependencies: `TaskStep`, `ContextSessionStatusLogic.key`
    package func steps(for sessionID: String?) -> [TaskStep] {
        let key = ContextSessionStatusLogic.key(sessionID)
        guard !key.isEmpty else { return [] }
        if let cached = stepsBySessionID[key] { return cached }
        let restored = databaseBridge.sessionSteps(forSessionID: key)
        if !restored.isEmpty {
            stepsBySessionID[key] = restored
        }
        return restored
    }

    /// - Input: chat id, an approved folder, and an optional expected owner from SQLite.
    /// - Output: canonical persisted project path, or nil without a binding.
    /// - What: keeps the chat's identity and shows the new workspace only after SQLite commits.
    /// - Dependencies: DatabaseBridge.bindSessionToRegisteredProject, Workspace, SessionProjectBindLogic.
    @MainActor
    @discardableResult
    package func bindSessionToProject(sessionID: String?, path: String,
                                      expectedStoredProjectID: String? = nil,
                                      handoff: ProjectlessFirstWriteHandoff? = nil) -> String? {
        guard let sessionID,
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let original = sessions.first(where: { $0.id == sessionID }) else {
            return nil
        }
        let normalized = ChatSession.normalizedPath(path)
        let existing = workspaces.first { ChatSession.normalizedPath($0.path) == normalized }
        let workspace = existing ?? Workspace(
            id: ProjectIdentityLogic.projectID(for: normalized),
            name: (normalized as NSString).lastPathComponent,
            path: normalized
        )
        let binding: DatabaseManager.SessionProjectBinding?
        if let handoff {
            do {
                binding = try handoff.commit(bridge: databaseBridge, sessionID: sessionID,
                    root: normalized, projectName: workspace.name)
            } catch {
                AppLog.reportFailure("Bind owned projectless chat", error: error)
                return nil
            }
        } else {
            binding = databaseBridge.bindSessionToRegisteredProject(sessionId: sessionID,
                projectPath: normalized, projectName: workspace.name, expectedStoredProjectID: expectedStoredProjectID)
        }
        guard let binding else { return nil }

        if existing == nil {
            // A project missing from the workspace list can still have a stored draft.
            if binding == .registeredAndBound {
                databaseBridge.clearSpecWizardDraft(projectPath: normalized)
                uiServices.specWizard.evict(projectPath: normalized)
            }
            workspaces.append(workspace)
            refreshProjectRegistry()
            selectWorkspace(workspace, reloadSessions: false)
        } else if selectedWorkspace?.id != workspace.id {
            selectedWorkspace = workspace
            defaults.set(workspace.id, forKey: windowPersistence.key(.lastWorkspaceID))
        }

        let bound = SessionProjectBindLogic.boundSession(original, to: normalized)
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index] = bound
        }
        selectedSession = bound
        return normalized
    }

    /// - Input: originating chat and the selection generation captured before presenting the sheet.
    /// - Output: true when the same selection is still current and the picker was not cancelled.
    /// - What: rejects an old approval even when the user switched away and back.
    /// - Dependencies: PresentationState, Task.isCancelled.
    package func isCurrentProjectlessBindingSelection(sessionID: String, generation: UUID) -> Bool {
        !Task.isCancelled && selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true &&
            presentation.projectlessBindingSelectionGeneration == generation
    }

    /// - Input: originating chat, agreed folder, and captured selection generation.
    /// - Output: persisted path or nil; no visible binding on stale selection or stored ownership.
    /// - What: promotes only a chat still owned by the standalone group in SQLite.
    /// - Dependencies: isCurrentProjectlessBindingSelection, bindSessionToProject.
    package func bindProjectlessSessionToProject(sessionID: String, path: String, generation: UUID, handoff: ProjectlessFirstWriteHandoff) -> String? {
        guard isCurrentProjectlessBindingSelection(sessionID: sessionID, generation: generation) else { return nil }
        return bindSessionToProject(
            sessionID: sessionID, path: path, expectedStoredProjectID: ChatSession.standaloneProjectKey, handoff: handoff
        )
    }
}
