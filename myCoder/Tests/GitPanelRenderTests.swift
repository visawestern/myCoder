import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер git-панели и её под-вью: заголовок ветки, панель действий, список
/// изменений и строка файла.
///
/// Входы: `NSHostingView`, реальный `AppState` и модели изменений; git-процессы
/// не запускаются (состояние задаётся напрямую).
/// Выходы: исполненные `body`-цепочки и builder-замыкания в двух темах и двух
/// размерах.
@MainActor
@Suite("Рендер: git-панель", .serialized)
struct GitPanelRenderTests {

    private func makeState() -> AppState {
        ViewSmokeHarness.makeState("git-panel")
    }

    private func diff(_ path: String, _ status: String,
                     _ additions: Int, _ deletions: Int) -> MimoVcsFileDiff {
        MimoVcsFileDiff(path: path, status: status,
                        additions: additions, deletions: deletions)
    }

    private func withGit(_ state: AppState) {
        state.vcsChanges = [
            diff("Sources/App/Service.swift", "modified", 12, 3),
            diff("README.md", "added", 5, 0),
            diff("old.txt", "deleted", 0, 8),
            diff("Sources/App/Untracked.swift", "untracked", 20, 1)
        ]
        state.sessionGitTotals = SessionGitTotals(additions: 37, deletions: 12)
        state.gitBranch = "main"
        state.gitBranches = ["main", "feature", "release/1.0"]
        state.gitRepositoryPath = "/tmp/some-repo"
    }

    @Test("GitPanelView: без изменений и с изменениями")
    func gitPanelView() {
        let state = makeState()
        ViewSmokeHarness.render(GitPanelView(), state: state)
        withGit(state)
        ViewSmokeHarness.render(GitPanelView(), state: state)
    }

    @Test("GitPanelView: с сообщением статуса и занятостью")
    func gitPanelBusy() {
        let state = makeState()
        withGit(state)
        state.gitStatusMessage = "Pushed successfully"
        ViewSmokeHarness.render(GitPanelView(), state: state)
    }

    @Test("BranchHeader: ветки, занятость и сообщение")
    func branchHeader() {
        ViewSmokeHarness.renderStandalone(
            BranchHeader(currentBranch: "main", branches: ["main"],
                         isBusy: false, statusMessage: nil, onSelect: { _ in }))
        ViewSmokeHarness.renderStandalone(
            BranchHeader(currentBranch: "release/1.0",
                         branches: ["main", "develop", "release/1.0"],
                         isBusy: true, statusMessage: "Switched to release/1.0",
                         onSelect: { _ in }))
    }

    @Test("GitActionBar: все комбинации занятости и изменений")
    func gitActionBar() {
        for isBusy in [false, true] {
            for hasChanges in [false, true] {
                ViewSmokeHarness.renderStandalone(
                    GitActionBar(onCommit: {}, onPush: {}, onPull: {}, onBranch: {},
                                 isBusy: isBusy, hasChanges: hasChanges,
                                 statusMessage: hasChanges ? nil : "Нет изменений"))
            }
        }
    }

    @Test("ChangesList/ChangeRow: все статусы файлов")
    func changesList() {
        let totals = SessionGitTotals(additions: 37, deletions: 12)
        ViewSmokeHarness.renderStandalone(
            ChangesList(changes: [], totals: totals))

        for status in ["modified", "added", "deleted", "untracked", "renamed"] {
            let change = diff("a/\(status).swift", status, 3, 1)
            ViewSmokeHarness.renderStandalone(
                ChangesList(changes: [change], totals: totals))
            ViewSmokeHarness.renderStandalone(ChangeRow(change: change))
        }
    }
}