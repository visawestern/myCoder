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
            } else if let message = snapshot.payload?.errorMessage {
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

    @discardableResult
    /// Commits all changes in the current workspace repository.
    ///
    /// - Input: commit message from the user/provider.
    /// - Output: true only when the repository accepted the commit.
    /// - What: guards a repository, marks the UI busy, runs the commit on a
    ///   utility thread through the injectable runner, publishes the status
    ///   and refreshes git state. Failures are surfaced, never silently hidden.
    /// - Dependencies: `gitCommitRunner` (default `GitRepository.commitAll`),
    ///   `notificationService`, `refreshGitFromLocal`.
    package func commitGitChanges(message: String) async -> Bool {
        guard let repoPath = gitRepositoryPath ?? selectedWorkspace.flatMap({ try? GitRepository.repositoryRoot(for: $0.path) }) else {
            await MainActor.run { gitStatusMessage = "No git repository for this workspace" }
            return false
        }

        beginGitBusy()
        await MainActor.run { gitStatusMessage = nil }
        defer { endGitBusy() }

        do {
            let runner = gitCommitRunner
            let result = try await Task.detached(priority: .utility) {
                if let runner { return try await runner(repoPath, message) }
                return try GitRepository.commitAll(in: repoPath, message: message)
            }.value
            await MainActor.run {
                gitStatusMessage = result.output.isEmpty ? "Committed successfully" : result.output
                notificationService.gitOperationComplete(operation: "Commit", details: message.prefix(80).description)
            }
            await refreshGitFromLocal()
            return true
        } catch {
            await MainActor.run {
                gitStatusMessage = error.localizedDescription
            }
            return false
        }
    }

    /// Pushes the current workspace branch to its configured remote.
    ///
    /// - Input: none (repository comes from `gitRepositoryPath`).
    /// - Output: none; the outcome is published in `gitStatusMessage`.
    /// - What: guards a repository, marks the UI busy, runs push through the
    ///   injectable runner and reports success/failure to the notification
    ///   service. No process is started when no repository is selected.
    /// - Dependencies: `gitPushRunner` (default `GitRepository.push`),
    ///   `notificationService`.
    package func pushGitChanges() async {
        guard let repoPath = gitRepositoryPath else {
            await MainActor.run { gitStatusMessage = "No git repository for this workspace" }
            return
        }

        beginGitBusy()
        await MainActor.run { gitStatusMessage = nil }
        defer { endGitBusy() }

        do {
            let runner = gitPushRunner
            let result = try await Task.detached(priority: .utility) {
                if let runner { return try await runner(repoPath) }
                return try GitRepository.push(in: repoPath)
            }.value
            await MainActor.run {
                gitStatusMessage = result.output.isEmpty ? "Pushed successfully" : result.output
                notificationService.gitOperationComplete(operation: "Push", details: result.output.isEmpty ? "Changes pushed to remote" : result.output)
            }
        } catch {
            await MainActor.run {
                gitStatusMessage = error.localizedDescription
            }
        }
    }

    /// - Input: ветка.
    /// - Output: нет.
    /// - What: при наличии репозитория делает checkout с индикатором занятости и обновляет состояние.
    /// - Dependencies: `gitRepositoryPath`, `beginGitBusy`, `endGitBusy`, `GitRepository`.
    package func checkoutGitBranch(_ branch: String) async {
        guard let repoPath = gitRepositoryPath else { return }

        beginGitBusy()
        defer { endGitBusy() }

        do {
            _ = try await Task.detached(priority: .utility) {
                try GitRepository.checkout(branch: branch, in: repoPath)
            }.value
            await refreshGitFromLocal()
            await MainActor.run {
                gitStatusMessage = "Switched to \(branch)"
            }
        } catch {
            await MainActor.run {
                gitStatusMessage = error.localizedDescription
            }
        }
    }

    /// Publishes the current workspace as a new GitHub repository via `gh`
    /// (shared by the publish wizard and the `/pr` slash command — E08).
    /// - Input: `ghPath` — String, `repoName` — String, `isPublic` — Bool
    /// - Output: нет
    /// - What: Publishes the current workspace as a new GitHub repository via `gh` (shared by the publish wizard and the `/pr` slash command — E08).
    /// - Dependencies: `GitPublishFlowLogic.isValidRepoName`, `Publishing`, `GitHub`, `GitHubCLIService.createRepository`, `Published`, `Failed`
    package func publishWorkspaceToGitHub(ghPath: String, repoName: String, isPublic: Bool) async {
        guard let path = selectedWorkspace?.path else { return }
        guard GitPublishFlowLogic.isValidRepoName(repoName) else { return }

        beginGitBusy()
        defer { endGitBusy() }
        await MainActor.run {
            gitStatusMessage = "Publishing to GitHub..."
        }

        do {
            let output = try await GitHubCLIService.createRepository(
                ghPath: ghPath,
                repoName: repoName,
                isPublic: isPublic,
                workspacePath: path
            )
            await MainActor.run {
                gitStatusMessage = output.isEmpty ? "Published to GitHub successfully!" : output
            }
            await refreshGitFromLocal()
        } catch {
            await MainActor.run {
                gitStatusMessage = "Failed to publish: \(error.localizedDescription)"
            }
        }
    }

    /// Creates a pull request for the current branch via `gh pr create`
    /// (Раздел 5 п.16 — real action for `/pr`).
    @discardableResult
    /// - Input: `title` — String, `body` — String
    /// - Output: Bool
    /// - What: Creates a pull request for the current branch via `gh pr create` (Раздел 5 п.16 — real action for `/pr`).
    /// - Dependencies: `GitPublishFlowLogic.ghExecutablePath`, `GitHub`, `CLI`, `Creating`, `GitHubCLIService.createPullRequest`, `Pull`
    package func createGitHubPullRequest(title: String, body: String) async -> Bool {
        guard let path = selectedWorkspace?.path,
              let ghPath = GitPublishFlowLogic.ghExecutablePath() else {
            await MainActor.run { gitStatusMessage = "GitHub CLI is not available — use the publish wizard." }
            return false
        }

        beginGitBusy()
        await MainActor.run {
            gitStatusMessage = "Creating pull request..."
        }
        defer { endGitBusy() }

        do {
            let output = try await GitHubCLIService.createPullRequest(
                ghPath: ghPath,
                title: title,
                body: body,
                workspacePath: path
            )
            await MainActor.run {
                gitStatusMessage = output.isEmpty ? "Pull request created" : output
                notificationService.gitOperationComplete(operation: "PR", details: title)
            }
            return true
        } catch {
            await MainActor.run {
                gitStatusMessage = "Failed to create PR: \(error.localizedDescription)"
            }
            return false
        }
    }

    /// - Input: ветка.
    /// - Output: нет.
    /// - What: обновляет ветку выбранного workspace и в списке.
    /// - Dependencies: `selectedWorkspace`, `workspaces`.
    private func updateWorkspaceBranch(_ branch: String) {
        guard var workspace = selectedWorkspace else { return }
        workspace.branch = branch
        selectedWorkspace = workspace
        if let index = workspaces.firstIndex(where: { $0.id == workspace.id }) {
            workspaces[index].branch = branch
        }
        if var session = selectedSession {
            session.branch = branch
            selectedSession = session
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].branch = branch
            }
        }
    }
}
