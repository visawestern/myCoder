import Foundation

/// Git actions of the router, kept out of the dispatch file (module size
/// budget). Commit and push consult the expected-task gate first.
extension AppActionRouter {

    /// - Input: action, params, appState
    /// - Output: JSON result
    /// - What: dispatches git actions; commit/push consult the expected-task gate
    /// - Dependencies: AppState, CommitGateLogic, GitHubCLIService
    package func gitAction(action: String,
                   params: [String: Any],
                   appState: AppState) async throws -> [String: Any] {
        switch action {
        case "git.refresh":
            _ = await appState.refreshGitFromLocal()
            return ["status": "refreshed", "message": appState.gitStatusMessage ?? ""]
        case "git.commit":
            if let blocked = Self.expectedTaskBlock(appState: appState) {
                return ["committed": false, "message": blocked]
            }
            let message = try requireString("message", params)
            let ok = await appState.commitGitChanges(message: message)
            return ["committed": ok, "message": appState.gitStatusMessage ?? ""]
        case "git.push":
            if let blocked = Self.expectedTaskBlock(appState: appState) {
                return ["pushed": false, "message": blocked]
            }
            await appState.pushGitChanges()
            return ["pushed": true, "message": appState.gitStatusMessage ?? ""]
        case "git.branch.checkout":
            let branch = try requireString("branch", params)
            await appState.checkoutGitBranch(branch)
            return ["branch": branch, "message": appState.gitStatusMessage ?? ""]
        case "git.pr.create":
            let title = try requireString("title", params)
            let body = params["body"] as? String ?? ""
            let workspacePath = (params["path"] as? String) ?? appState.selectedWorkspace?.path ?? ""
            guard !workspacePath.isEmpty else {
                throw AppActionError.missingParameter("path")
            }
            guard let ghPath = GitPublishFlowLogic.ghExecutablePath() else {
                throw AppActionError.failed("gh CLI not found")
            }
            do {
                let output = try await GitHubCLIService.createPullRequest(
                    ghPath: ghPath, title: title, body: body, workspacePath: workspacePath)
                return ["created": true, "output": output]
            } catch {
                throw AppActionError.failed(error.localizedDescription)
            }
        default:
            throw AppActionError.unknownAction(action)
        }
    }
}
