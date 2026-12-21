import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Guard-ветви `AppState+Git` без запуска `gh`: отсутствующий workspace,
/// невалидное имя репозитория, недоступный GitHub CLI.
@MainActor
@Suite("AppState Git — guard-ветви")
struct AppStateGitGuardTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("git-guard"))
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

    @Test("stale git refresh is discarded after selection change (F-AMT-2)")
    func staleRefreshDiscarded() {
        #expect(!SessionContextLoader.shouldApplyGitRefresh(
            capturedDirectory: "/tmp/a", selectedWorkspacePath: "/tmp/b", selectedSessionDirectory: nil))
        #expect(SessionContextLoader.shouldApplyGitRefresh(
            capturedDirectory: "/tmp/a", selectedWorkspacePath: "/tmp/a", selectedSessionDirectory: nil))
        #expect(SessionContextLoader.shouldApplyGitRefresh(
            capturedDirectory: "/tmp/a", selectedWorkspacePath: "/tmp/b", selectedSessionDirectory: "/tmp/a"))
        #expect(!SessionContextLoader.shouldApplyGitRefresh(
            capturedDirectory: nil, selectedWorkspacePath: "/tmp/a", selectedSessionDirectory: nil))
    }

    @Test("A completed local Git refresh updates only the selected repository")
    func localGitRefreshRespectsSelection() async throws {
        try #require(TestRunDetector.isRunningTests)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-refresh-owner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record("Could not remove the Git fixture: \(error)")
            }
        }
        let old = try gitFixture(in: root, branch: "old-fixture")
        let current = try gitFixture(in: root, branch: "current-fixture")
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: root)
        let state = AppState(defaults: TestDefaults("git-refresh-owner"), databaseBridge: bridge)
        state.workspaces = [old, current]
        state.selectedWorkspace = current

        let live = await state.refreshGitFromLocal(directory: current.path)
        try #require(!live.failed && live.changeCount == 1)
        #expect(state.gitRepositoryPath == GitRepository.normalizePath(current.path))
        #expect(state.gitBranch == "current-fixture")
        let visibleChanges = state.vcsChanges
        #expect(visibleChanges.map(\.path) == ["current-fixture.txt"])
        #expect(state.selectedWorkspace?.branch == "current-fixture")
        #expect(state.workspaces.first(where: { $0.id == current.id })?.branch == "current-fixture")
        state.gitStatusMessage = "current-selection sentinel"

        // A refresh queued by the previous selection still completes successfully.
        // It must not replace any values of the currently selected repository.
        let stale = await state.refreshGitFromLocal(directory: old.path)
        try #require(!stale.failed && stale.changeCount == 1)
        #expect(state.gitRepositoryPath == GitRepository.normalizePath(current.path))
        #expect(state.gitBranch == "current-fixture")
        #expect(state.gitBranches == ["current-fixture"])
        #expect(state.vcsChanges == visibleChanges)
        #expect(state.selectedWorkspace?.branch == "current-fixture")
        #expect(state.workspaces.first(where: { $0.id == current.id })?.branch == "current-fixture")
        #expect(state.gitStatusMessage == "current-selection sentinel")
        #expect(!state.isGitBusy)
    }

    @Test("remote Git context still revalidates the selected session (F-AMT-2)")
    func remoteGitContextRevalidatesSelection() throws {
        let ctx = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+Context.swift")
        #expect(ctx.contains("selectedSession?.id == sessionID"))
    }

    /// Creates one commit and one uncommitted change inside the disposable fixture.
    private func gitFixture(in root: URL, branch: String) throws -> Workspace {
        let repo = root.appendingPathComponent(branch, isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
        let file = repo.appendingPathComponent("\(branch).txt")
        try "fixture\n".write(to: file, atomically: true, encoding: .utf8)
        try GitRepository.run(["-c", "init.templateDir=", "init", "-b", branch], in: repo.path)
        try GitRepository.run(["add", "--", file.lastPathComponent], in: repo.path)
        try GitRepository.run([
            "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false",
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "commit", "-m", "fixture"
        ], in: repo.path)
        try "fixture\nchange\n".write(to: file, atomically: true, encoding: .utf8)
        return Workspace(name: branch, path: repo.path)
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
