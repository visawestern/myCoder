import Foundation
import SwiftUI
import AppKit

/// Действия Git: коммит, пуш, смена ветки, публикация и PR.
extension AppState {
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
    func updateWorkspaceBranch(_ branch: String) {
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
