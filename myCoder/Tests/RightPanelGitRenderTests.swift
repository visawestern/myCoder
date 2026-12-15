import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие git-секции правой панели и самой панели в состояниях:
/// репозиторий с изменениями, репозиторий без изменений, неинициализированный
/// git и свёрнутые/развёрнутые секции.
///
/// Входы: реальный `AppState` (тестовый дом UserDefaults) и `NSHostingView`;
/// git-состояние задаётся напрямую — процессы не запускаются.
/// Выходы: исполненные `body`-цепочки и builder-замыкания в двух размерах.
@MainActor
@Suite("Рендер: правая панель и git-секция", .serialized)
struct RightPanelGitRenderTests {

    private func makeState() -> AppState {
        ViewSmokeHarness.makeState("right-panel-git")
    }

    private func spoiler(_ collapsed: Set<RightPanelSection> = []) -> RightPanelSpoilerBinding {
        RightPanelSpoilerBinding(collapsed: collapsed, onToggle: { _ in })
    }

    private func withChanges(_ state: AppState) {
        state.vcsChanges = [
            MimoVcsFileDiff(path: "a.swift", status: "modified", additions: 10, deletions: 2),
            MimoVcsFileDiff(path: "b.md", status: "added", additions: 4, deletions: 0)
        ]
        state.sessionGitTotals = SessionGitTotals(additions: 14, deletions: 2)
        state.gitBranch = "main"
        state.gitBranches = ["main", "feature"]
        state.gitRepositoryPath = "/tmp/some-repo"
    }

    // MARK: - GitToolsSection

    @Test("GitToolsSection: изменения есть — сводка и список файлов")
    func gitToolsWithChanges() {
        let state = makeState()
        withChanges(state)
        for collapsed in [[RightPanelSection](), [.git]] {
            ViewSmokeHarness.render(
                GitToolsSection(spoiler: spoiler(Set(collapsed))), state: state)
        }
    }

    @Test("GitToolsSection: изменений нет и git не инициализирован")
    func gitToolsWithoutChanges() {
        let state = makeState()
        ViewSmokeHarness.render(GitToolsSection(spoiler: spoiler()), state: state)
        state.gitBranches = ["main"]
        ViewSmokeHarness.render(GitToolsSection(spoiler: spoiler([.git])), state: state)
    }

    // MARK: - RightPanelView

    @Test("RightPanelView: пустое состояние и с git-изменениями")
    func rightPanelView() {
        let state = makeState()
        ViewSmokeHarness.render(RightPanelView(), state: state)
        withChanges(state)
        ViewSmokeHarness.render(RightPanelView(), state: state)
    }

    @Test("RightPanelView: с шагами плана и субагентами")
    func rightPanelWithPlan() {
        let state = makeState()
        state.currentSteps = [
            TaskStep(title: "Прочитать спека", status: .completed),
            TaskStep(title: "Написать код", status: .inProgress),
            TaskStep(title: "Прогнать тесты", status: .waiting)
        ]
        ViewSmokeHarness.render(RightPanelView(), state: state)
        withChanges(state)
        ViewSmokeHarness.render(RightPanelView(), state: state)
    }
}