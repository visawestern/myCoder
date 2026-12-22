import Foundation
import SwiftUI
import AppKit

/// Журнал и этапы подготовки контекста.
extension AppState {
    /// True while the SELECTED chat compiles its point context
    /// (user directive D1: the loader says "собираем точечный контекст").
    package var isCompilingContext: Bool {
        ContextSessionStatusLogic.isCompiling(
            compiling: contextCompilingSessionIDs,
            selectedSessionID: selectedSessionID
        )
    }

    /// Current stage line of the SELECTED chat.
    package var contextPreparationStage: String {
        ContextSessionStatusLogic.stage(
            stages: contextPreparationStages,
            selectedSessionID: selectedSessionID
        )
    }

    /// Context-assembly journal of the SELECTED chat.
    package var contextAssemblyLog: ContextAssemblyLogLogic.Log {
        ContextSessionStatusLogic.log(
            logs: contextAssemblyLogs,
            selectedSessionID: selectedSessionID
        )
    }

    /// Begin a context-assembly run for one chat.
    ///
    /// Вход: `sessionID` — чат, которому принадлежит отправка.
    /// Выход: нет; повторный вызов идемпотентен.
    /// Зависимости: `ContextSessionStatusLogic.key`.
    /// - Input: `sessionID` — String?
    /// - Output: нет
    /// - What: Begin a context-assembly run for one chat.
    /// - Dependencies: `ContextSessionStatusLogic.key`
    package func beginContextCompilation(sessionID: String?) {
        let key = ContextSessionStatusLogic.key(sessionID)
        guard !key.isEmpty else { return }
        contextCompilingSessionIDs.insert(key)
    }

    /// End a context-assembly run for one chat.
    ///
    /// Вход: `sessionID` — чат, в котором сборка завершилась.
    /// Выход: нет.
    /// Зависимости: `ContextSessionStatusLogic.key`.
    /// - Input: `sessionID` — String?
    /// - Output: нет
    /// - What: End a context-assembly run for one chat.
    /// - Dependencies: `ContextSessionStatusLogic.key`
    package func endContextCompilation(sessionID: String?) {
        let key = ContextSessionStatusLogic.key(sessionID)
        guard !key.isEmpty else { return }
        contextCompilingSessionIDs.remove(key)
    }

    /// Store the current stage line for one chat.
    ///
    /// Вход: `line` — текст стадии; `sessionID` — чат сборки.
    /// Выход: нет.
    /// Зависимости: `ContextSessionStatusLogic.key`.
    /// - Input: `line` — String, `sessionID` — String?
    /// - Output: нет
    /// - What: Store the current stage line for one chat.
    /// - Dependencies: `ContextSessionStatusLogic.key`
    package func setContextStage(_ line: String, sessionID: String?) {
        let key = ContextSessionStatusLogic.key(sessionID)
        guard !key.isEmpty else { return }
        contextPreparationStages[key] = line
    }

    /// - Input: `sessionID`.
    /// - Output: нет.
    /// - What: на main actor берёт каталог и git-сводку сессии и загружает контекст.
    /// - Dependencies: `SessionContextLoader`, `MainActor.run`.
    package func loadSessionContext(sessionID: String) async {
        let context = await MainActor.run { () -> (directory: String?, summary: MimoSessionSummary?) in
            let session = self.sessions.first(where: { $0.id == sessionID }) ?? self.selectedSession
            let directory = SessionContextLoader.gitDirectoryPath(
                workspacePath: self.selectedWorkspace?.path,
                sessionDirectory: session?.directory
            )
            return (directory, session?.gitSummary)
        }

        let localResult = await refreshGitFromLocal(directory: context.directory)

        let shouldFetchRemote = SessionContextLoader.shouldFetchRemoteGit(
            localChangeCount: localResult.changeCount,
            localGitFailed: localResult.failed
        )
        guard shouldFetchRemote else { return }

        await SessionContextLoader.refreshRemoteGit(
            sessionID: sessionID,
            summary: context.summary,
            selectedSessionID: { self.selectedSession?.id },
            fetchDiff: {
                try await self.mimoClient.vcsDiff(directory: context.directory, mode: .git).files
            },
            apply: { update in
                switch update {
                case .diff(let files, let totals):
                    self.vcsChanges = files
                    self.sessionGitTotals = totals
                    self.gitStatusMessage = nil
                case .summary(let totals):
                    self.sessionGitTotals = totals
                }
            },
            reportFailure: { error in
                AppLog.append("Failed to load session git context: \(error)")
            }
        )
    }
}
