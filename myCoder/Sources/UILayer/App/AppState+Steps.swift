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

    /// Улучшение текущего чата до проекта (директива 2026-11-13): чат НЕ
    /// заменяется новым — та же сессия привязывается к папке проекта. Модель,
    /// сообщения, цель и шаги сохраняются; меняется только рабочая папка и
    /// статус «открыт проект».
    ///
    /// Вход: `sessionID` — чат; `path` — папка проекта.
    /// Выход: нормализованный путь проекта или nil (чат не найден/путь пуст).
    /// Зависимости: `createNewProject`, `DatabaseBridge.bindSessionToProject`,
    /// `SessionProjectBindLogic`.
    @MainActor
    @discardableResult
    /// - Input: `sessionID` — String?, `path` — String
    /// - Output: String?
    /// - What: Улучшение текущего чата до проекта (директива 2026-11-13): чат НЕ заменяется новым — та же сессия привязывается к папке проекта. Модель, сообщения, цель и шаги сохраняются; меняется только рабочая папка и статус «открыт проект».
    /// - Dependencies: `ChatSession.normalizedPath`, `SessionProjectBindLogic.boundSession`
    package func bindSessionToProject(sessionID: String?, path: String) -> String? {
        guard let sessionID,
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let original = sessions.first(where: { $0.id == sessionID }) else {
            return nil
        }
        let normalized = ChatSession.normalizedPath(path)
        // Проект регистрируется (если его ещё нет) — workspace и запись в БД.
        // Внимание: для уже существующего другого проекта addWorkspace вызывает
        // selectWorkspace, который синхронно делает sessions = [] (F-AMT-1):
        // индекс в старом массиве после этого вызова недействителен.
        // An existing project keeps its spec-wizard draft and the chat stays
        // selected: `createNewProject` clears the draft and, via
        // `addWorkspace`, reselects the project and empties `sessions`
        // (audit 2026-12-11, F38). Only a new folder is created as a project.
        if let existing = workspaces.first(where: {
            ChatSession.normalizedPath($0.path) == normalized
        }) {
            // Keep the DB row in step, as `addWorkspace` does, without reselecting.
            createOrUpdateProject(id: existing.id, name: existing.name,
                                  path: normalized, gitBranch: existing.branch)
        } else {
            createNewProject(name: (normalized as NSString).lastPathComponent, path: normalized)
        }
        // Та же сессия, новая папка. Обновляем в памяти только если сессия
        // всё ещё загружена; иначе строку принесёт асинхронная загрузка
        // уже после БД-привязки ниже.
        let bound = SessionProjectBindLogic.boundSession(original, to: normalized)
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index] = bound
        }
        selectedSession = bound
        // Статус «открыт проект»: выбираем workspace проекта без сброса сессии.
        if let workspace = workspaces.first(where: {
            ChatSession.normalizedPath($0.path) == normalized
        }) {
            if selectedWorkspace?.id != workspace.id {
                selectedWorkspace = workspace
                defaults.set(workspace.id, forKey: "com.mycoder.lastWorkspaceID")
            }
        }
        _ = databaseBridge.bindSessionToProject(
            sessionId: sessionID,
            projectId: normalized,
            directory: normalized
        )
        return normalized
    }
}
