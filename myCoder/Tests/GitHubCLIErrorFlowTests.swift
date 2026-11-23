import Foundation
import Testing
@testable import myCoder

/// Error-ветви GitHubCLI/createRepository/createPullRequest с несуществующим
/// gh-путом: реальный `gh` не запускается, но вся обработка результата покрыта.
@Suite("GitHub CLI — error flow")
struct GitHubCLIErrorFlowTests {

    private let missingGh = "/tmp/mycoder-no-such-gh-\(UUID().uuidString)"

    @Test("createRepository: launch error → commandFailed")
    func createRepoLaunchError() async {
        do {
            _ = try await GitHubCLIService.createRepository(
                ghPath: missingGh, repoName: "repo", isPublic: true,
                workspacePath: "/tmp"
            )
            Issue.record("expected commandFailed")
        } catch GitHubCLIError.commandFailed(let output) {
            #expect(!output.isEmpty)
        } catch {
            Issue.record("wrong error: \(error)")
        }
    }

    @Test("createPullRequest: пустое тело и launch error")
    func createPRError() async {
        do {
            _ = try await GitHubCLIService.createPullRequest(
                ghPath: missingGh, title: "T", body: "   ", workspacePath: "/tmp"
            )
            Issue.record("expected commandFailed")
        } catch GitHubCLIError.commandFailed { /* ожидаемо */ }
        catch { Issue.record("wrong error: \(error)") }
    }

    @Test("AppState publish: catch error → isGitBusy сброшен, сообщение об ошибке")
    @MainActor
    func publishErrorFlow() async {
        let state = AppState(defaults: UserDefaults(suiteName: "gh-flow-\(UUID().uuidString)")!)
        state.selectedWorkspace = Workspace(id: "w", name: "P", path: "/tmp")
        await state.publishWorkspaceToGitHub(
            ghPath: missingGh, repoName: "repo", isPublic: false
        )
        #expect(!state.isGitBusy)
        #expect((state.gitStatusMessage ?? "").contains("Failed to publish"))
    }
}
