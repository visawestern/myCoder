import Foundation
import Testing
@testable import myCoder

/// Guard-ветви `AppState+Git` без запуска `gh`: отсутствующий workspace,
/// невалидное имя репозитория, недоступный GitHub CLI.
@MainActor
@Suite("AppState Git — guard-ветви")
struct AppStateGitGuardTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "git-guard-\(UUID().uuidString)")!)
    }

    @Test("publishWorkspaceToGitHub без workspace — no-op без падения")
    func publishNoWorkspace() async {
        let state = makeState()
        #expect(state.selectedWorkspace == nil)
        await state.publishWorkspaceToGitHub(ghPath: "/usr/bin/gh", repoName: "repo", isPublic: true)
        #expect(!state.isGitBusy)
    }

    @Test("publishWorkspaceToGitHub невалидное имя — no-op")
    func publishInvalidRepoName() async {
        let state = makeState()
        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: "/tmp/p")
        await state.publishWorkspaceToGitHub(ghPath: "/usr/bin/gh", repoName: "   ", isPublic: true)
        #expect(!state.isGitBusy)
        #expect(state.gitStatusMessage == nil || state.gitStatusMessage?.isEmpty == true)
    }

    @Test("isGitBusy — производное счётчика: парные begin/end, лишние end не в минус")
    func gitBusyCounterSemantics() {
        let state = makeState()
        #expect(!state.isGitBusy)
        state.beginGitBusy()
        state.beginGitBusy()
        #expect(state.isGitBusy)
        state.endGitBusy()
        #expect(state.isGitBusy, "вторая операция ещё идёт")
        state.endGitBusy()
        #expect(!state.isGitBusy)
        state.endGitBusy()
        #expect(!state.isGitBusy)
        #expect(state.gitBusyCount == 0)
    }

    @Test("createGitHubPullRequest без workspace — false + сообщение")
    func prNoWorkspace() async {
        let state = makeState()
        let result = await state.createGitHubPullRequest(title: "T", body: "B")
        #expect(!result)
        #expect(state.gitStatusMessage?.contains("not available") == true)
    }
}
