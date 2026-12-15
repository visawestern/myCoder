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

    package static func gitDirectoryPath(workspacePath: String?, sessionDirectory: String?) -> String? {
        let session = ChatSession.normalizedPath(sessionDirectory ?? "")
        if !session.isEmpty { return session }
        let workspace = ChatSession.normalizedPath(workspacePath ?? "")
        return workspace.isEmpty ? nil : workspace
    }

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
