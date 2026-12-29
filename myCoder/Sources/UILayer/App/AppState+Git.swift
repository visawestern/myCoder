import Foundation
import SwiftUI
import AppKit

/// Обновление Git, коммиты, push и запросы на слияние.
extension AppState {
    /// - Input: явный id сессии или nil.
    /// - Output: нет.
    /// - What: в фоне резолвит сессию и планирует git-обновление.
    /// - Dependencies: `GitRefreshScheduler.resolvedSessionID`, `MainActor.run`.
    package func scheduleGitRefresh(sessionID explicitSessionID: String? = nil) {
        Task { [weak self] in
            guard let self else { return }
            let sessionID = await MainActor.run {
                GitRefreshScheduler.resolvedSessionID(
                    explicit: explicitSessionID,
                    selected: self.selectedSession?.id
                )
            }
            if let sessionID {
                await self.loadSessionContext(sessionID: sessionID)
            } else {
                _ = await self.refreshGitFromLocal()
            }
        }
    }

    package struct GitRefreshResult {
        package let changeCount: Int
        package let failed: Bool

        package init(changeCount: Int, failed: Bool) {
            self.changeCount = changeCount
            self.failed = failed
        }
    }

    @discardableResult
    /// - Input: каталог или nil.
    /// - Output: результат обновления.
    /// - What: склеивает одинаковые запросы через coalescer по ключу каталога.
    /// - Dependencies: `gitRefreshCoalescer`, `performRefreshGitFromLocal`.
    package func refreshGitFromLocal(directory: String? = nil) async -> GitRefreshResult {
        let key = directory ?? "__default__"
        return await gitRefreshCoalescer.run(key: key) {
            await self.performRefreshGitFromLocal(directory: directory)
        }
    }

    /// - Input: каталог или nil.
    /// - Output: результат обновления.
    /// - What: резолвит каталог на main actor и читает git-состояние.
    /// - Dependencies: `GitRepository`, `MainActor.run`.
    private func performRefreshGitFromLocal(directory: String?) async -> GitRefreshResult {
        let offeredVisit = workspaceSceneBackendVisit
        let resolvedDirectory = await MainActor.run { () -> String? in
            if let directory {
                return directory
            }
            return SessionContextLoader.gitDirectoryPath(
                workspacePath: self.selectedWorkspace?.path,
                sessionDirectory: self.selectedSession?.directory
            )
        }

        guard let workspacePath = resolvedDirectory else {
            await MainActor.run {
                gitRepositoryPath = nil
            }
            return GitRefreshResult(changeCount: 0, failed: true)
        }

        beginGitBusy()
        defer { endGitBusy() }

        let snapshot = await Task.detached(priority: .utility) { () -> (result: GitRefreshResult, payload: GitRefreshPayload?) in
            do {
                let root = try GitRepository.repositoryRoot(for: workspacePath)
                let branch = GitRepository.currentBranch(in: root)
                let branches = try GitRepository.branches(in: root)
                let localChanges = try GitRepository.workingTreeChanges(in: root)
                let vcs = GitRepository.toVcsFileDiffs(localChanges)
                return (
                    GitRefreshResult(changeCount: vcs.count, failed: false),
                    GitRefreshPayload(
                        root: root,
                        branch: branch,
                        branches: branches,
                        vcs: vcs,
                        errorMessage: nil
                    )
                )
            } catch {
                return (
                    GitRefreshResult(changeCount: 0, failed: true),
                    GitRefreshPayload(
                        root: nil,
                        branch: nil,
                        branches: nil,
                        vcs: nil,
                        errorMessage: error.localizedDescription
                    )
                )
            }
        }.value

        await MainActor.run {
            // F-AMT-2: применяем только если выбор всё ещё тот же каталог —
            // иначе поля (и gitRepositoryPath для commit) уедут чужому проекту.
            guard SessionContextLoader.shouldApplyGitRefresh(
                capturedDirectory: resolvedDirectory,
                selectedWorkspacePath: self.selectedWorkspace?.path,
                selectedSessionDirectory: self.selectedSession?.directory) else { return }
            if let payload = snapshot.payload, let root = payload.root, let branch = payload.branch,
               let branches = payload.branches, let vcs = payload.vcs {
                self.gitRepositoryPath = root
                self.gitBranch = branch
                self.gitBranches = branches
                self.vcsChanges = vcs
                self.sessionGitTotals = SessionContextLoader.gitTotals(vcsFiles: vcs, sessionSummary: nil)
                self.gitStatusMessage = nil
                self.updateWorkspaceBranch(branch)
                self.recordGitRepositoryBinding(root: root, workspacePath: workspacePath, backendVisit: offeredVisit)
            } else if let message = snapshot.payload?.errorMessage {
                if offeredVisit == self.workspaceSceneBackendVisit,
                   WorkspaceSceneSelectionScope.sameBytes(workspacePath, self.selectedWorkspace?.path) {
                    self.git.repositoryBinding = nil
                }
                self.gitStatusMessage = message
            }
        }

        return snapshot.result
    }

    private struct GitRefreshPayload {
        package let root: String?
        package let branch: String?
        package let branches: [String]?
        package let vcs: [MimoVcsFileDiff]?
        package let errorMessage: String?
    }

    /// Занятость git-операциями: производное от `gitBusyCount` (единственный
    /// источник правды). Прямые присваивания запрещены конструкцией —
    /// вьюхи и операции ходят только через begin/endGitBusy (live-баг
    /// рассинхрона 2026-12-08: «вечный спиннер» в панели Git).
    package var isGitBusy: Bool { gitBusyCount > 0 }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: увеличивает счётчик git-операций; `isGitBusy` — производное.
    /// - Dependencies: `gitBusyCount`.
    package func beginGitBusy() {
        gitBusyCount += 1
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: уменьшает счётчик (не ниже нуля); пара к `beginGitBusy`,
    ///   вызывать из `defer` синхронно — без разрыва между операциями.
    /// - Dependencies: `gitBusyCount`.
    package func endGitBusy() {
        gitBusyCount = max(0, gitBusyCount - 1)
    }

}
