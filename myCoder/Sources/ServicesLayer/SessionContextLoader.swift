import Foundation

import MyCoderCore
import MyCoderStorage
package struct SessionGitTotals {
    package let additions: Int
    package let deletions: Int

    package init(additions: Int, deletions: Int) {
        self.additions = additions
        self.deletions = deletions
    }

    package var formatted: String { "+\(additions) -\(deletions)" }
}

package enum SessionContextLoader {

    /// - Input: путь workspace и каталог сессии.
    /// - Output: нормализованный каталог сессии, иначе workspace, иначе nil.
    /// - What: приоритет у каталога сессии.
    /// - Dependencies: `ChatSession.normalizedPath`.
    package static func gitDirectoryPath(workspacePath: String?, sessionDirectory: String?) -> String? {
        let session = ChatSession.normalizedPath(sessionDirectory ?? "")
        if !session.isEmpty { return session }
        let workspace = ChatSession.normalizedPath(workspacePath ?? "")
        return workspace.isEmpty ? nil : workspace
    }

    /// - Input: число локальных изменений и флаг сбоя git.
    /// - Output: true, если нужно тянуть remote-данные.
    /// - What: сейчас решает только сбой локального git (первый параметр не используется).
    /// - Dependencies: нет.
    package static func shouldFetchRemoteGit(localChangeCount: Int, localGitFailed: Bool) -> Bool {
        _ = localChangeCount
        return localGitFailed
    }

    /// F-AMT-2: результат git-refresh применяется, только если текущий выбор
    /// всё ещё указывает на тот же каталог, для которого считали. Без этого
    /// переключение чата посреди refresh позволяло старому результату
    /// перезаписать поля нового чата — вплоть до commit в чужой репозиторий
    /// через устаревший `gitRepositoryPath`.
    /// - Input: каталог захвата в начале refresh и текущий выбор.
    /// - Output: true, когда каталоги совпадают (после нормализации).
    /// - What: тот же `gitDirectoryPath`, что и при захвате; сравнение
    ///   нормализованных строк.
    /// - Dependencies: `gitDirectoryPath`, `ChatSession.normalizedPath`.
    package static func shouldApplyGitRefresh(capturedDirectory: String?,
                                      selectedWorkspacePath: String?,
                                      selectedSessionDirectory: String?) -> Bool {
        let captured = capturedDirectory.map { ChatSession.normalizedPath($0) }
        let current = gitDirectoryPath(workspacePath: selectedWorkspacePath,
                                       sessionDirectory: selectedSessionDirectory)
        return current != nil && current == captured
    }

    package enum RemoteGitUpdate {
        case diff(files: [MimoVcsFileDiff], totals: SessionGitTotals)
        case summary(SessionGitTotals)
    }

    /// - Input: владелец запроса, сохранённая сводка и границы получения/публикации.
    /// - Output: изменение выбранного чата или только диагностика сбоя.
    /// - What: сверяет владельца после ожидания, а не до; при ошибке не стирает дифф.
    /// - Dependencies: `gitTotals`, источник диффа, текущий выбор, обработчики.
    @MainActor
    package static func refreshRemoteGit(
        sessionID: String,
        summary: MimoSessionSummary?,
        selectedSessionID: () -> String?,
        fetchDiff: () async throws -> [MimoVcsFileDiff],
        apply: (RemoteGitUpdate) -> Void,
        reportFailure: (any Error) -> Void
    ) async {
        do {
            let files = try await fetchDiff()
            let totals = gitTotals(vcsFiles: files, sessionSummary: summary)
            // F-AMT-2: проверка владельца и запись идут на MainActor без await.
            guard selectedSessionID() == sessionID else { return }
            apply(.diff(files: files, totals: totals))
        } catch {
            if selectedSessionID() == sessionID, let summary {
                apply(.summary(gitTotals(vcsFiles: [], sessionSummary: summary)))
            }
            reportFailure(error)
        }
    }

    /// - Input: диффы VCS и сводка сессии.
    /// - Output: суммарные additions/deletions.
    /// - What: суммирует VCS-данные, иначе берёт из сводки сессии.
    /// - Dependencies: `MimoVcsFileDiff`, `MimoSessionSummary`, `SessionGitTotals`.
    package static func gitTotals(vcsFiles: [MimoVcsFileDiff], sessionSummary: MimoSessionSummary?) -> SessionGitTotals {
        let vcsAdd = vcsFiles.reduce(0) { $0 + $1.additions }
        let vcsDel = vcsFiles.reduce(0) { $0 + $1.deletions }

        if vcsAdd > 0 || vcsDel > 0 || !vcsFiles.isEmpty {
            return SessionGitTotals(additions: vcsAdd, deletions: vcsDel)
        }

        if let summary = sessionSummary {
            return SessionGitTotals(additions: summary.additions, deletions: summary.deletions)
        }

        return SessionGitTotals(additions: 0, deletions: 0)
    }
}
