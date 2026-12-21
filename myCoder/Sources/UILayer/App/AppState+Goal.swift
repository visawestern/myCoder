import Foundation
import SwiftUI
import AppKit

/// Цель сессии и отмена последнего действия.
extension AppState {
    /// Per-project undo manager, created lazily when a workspace is active.
    /// Replaces the legacy global `UndoRedoManager` (Round 7).
    package var projectUndoManager: ProjectUndoManager? {
        guard let path = selectedWorkspace?.path else { return nil }
        return try? ProjectUndoManager(projectPath: path)
    }

    package var currentSessionGoal: String? { selectedSession?.sessionGoal }

    /// Scope of a goal for a concrete chat, not just the selected one.
    ///
    /// Вход: `sessionID` — чат, для которого исполняется инструмент.
    /// Выход: `GoalContext` с id чата и его проектом (nil для standalone).
    /// Зависимости: `DatabaseBridge.sessionDirectory`,
    /// `GoalContextLogic.context`.
    /// - Input: `sessionID` — String?
    /// - Output: GoalContext
    /// - What: Scope of a goal for a concrete chat, not just the selected one.
    /// - Dependencies: `GoalContext`, `ContextSessionStatusLogic.key`, `GoalContextLogic.context`
    package func goalContext(for sessionID: String?) -> GoalContext {
        let resolvedID = ContextSessionStatusLogic.key(sessionID).isEmpty
            ? selectedSession?.id
            : sessionID
        let directory = resolvedID.flatMap {
            databaseBridge.sessionDirectory(forSessionID: $0)
        } ?? selectedSession?.directory
        return GoalContextLogic.context(
            chatID: resolvedID,
            sessionDirectory: directory,
            selectedWorkspacePath: selectedWorkspace?.path
        )
    }

    /// Undo the most recent project-scoped file change and make every outcome
    /// visible. The old command discarded both the Bool result and thrown
    /// errors, leaving users unable to tell whether anything happened.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Undo the most recent project-scoped file change and make every outcome visible. The old command discarded both the Bool result and thrown errors, leaving users unable to tell whether anything happened.
    /// - Dependencies: `UndoActionFeedbackLogic.message`, `UndoActionFeedbackLogic.tone`, `UndoActionResult`
    package func undoLastAction() {
        guard selectedSession != nil else {
            publishShellActionNotice(
                UndoActionFeedbackLogic.message(for: .nothingToUndo),
                tone: UndoActionFeedbackLogic.tone(for: .nothingToUndo)
            )
            return
        }
        guard let projectUndoManager else {
            publishShellActionNotice(
                UndoActionFeedbackLogic.message(for: .nothingToUndo),
                tone: UndoActionFeedbackLogic.tone(for: .nothingToUndo)
            )
            return
        }
        let result: UndoActionResult
        do {
            let didUndo = try projectUndoManager.undoMostRecent(sessionId: selectedSession?.id ?? "")
            result = didUndo ? .undone : .nothingToUndo
        } catch {
            result = .failed(error.localizedDescription)
        }
        publishShellActionNotice(
            UndoActionFeedbackLogic.message(for: result),
            tone: UndoActionFeedbackLogic.tone(for: result)
        )
        if result == .undone {
            let directory = selectedWorkspace?.path
            Task { await refreshGitFromLocal(directory: directory) }
        }
    }

    @MainActor
    /// - Input: `message`; `tone` — тон уведомления.
    /// - Output: нет.
    /// - What: показывает уведомление и через 2.5 с убирает его, если задача не отменена.
    /// - Dependencies: `UndoActionFeedbackTone`, `MainActor.run`, `Task.sleep`.
    private func publishShellActionNotice(
        _ message: String,
        tone: UndoActionFeedbackTone
    ) {
        shellActionNotice = message
        shellActionNoticeTone = tone
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self?.shellActionNotice == message else { return }
                self?.shellActionNotice = nil
            }
        }
    }

    /// Set the goal on the selected session, persist in-memory and to the DB
    /// so it survives restarts (plan Раздел 5 Блок 1 п.10).
    /// - Input: `goal` — String
    /// - Output: нет
    /// - What: Set the goal on the selected session, persist in-memory and to the DB so it survives restarts (plan Раздел 5 Блок 1 п.10).
    /// - Dependencies: `SessionGoalPersistenceLogic.normalizedGoal`
    package func setCurrentSessionGoal(_ goal: String) {
        guard let sessionID = sessionRecords.selectedID else { return }
        let value = SessionGoalPersistenceLogic.normalizedGoal(goal)
        // Observation readers can synchronously edit this goal again.
        // Persist this revision first so an inner edit remains the last write.
        databaseBridge.setSessionGoal(sessionId: sessionID, goal: value)
        updateSessionRecord(id: sessionID) { $0.sessionGoal = value }
    }
}
