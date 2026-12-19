import Foundation
import Observation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Правая сторона окна: «Проекты» и консоль чата («звёздочка») — две разные
/// панели, одновременно их не бывает (требование владельца 2026-12-17).
@MainActor
@Suite("Правая панель: либо проекты, либо консоль")
struct RightSidebarExclusivityTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("right-sidebar"))
    }

    @Test("Открытие консоли закрывает «Проекты»")
    func consoleHidesProjects() {
        let state = makeState()
        state.showGoal = true
        state.consoleVisible = true
        #expect(!state.showGoal)
        #expect(state.consoleVisible)
    }

    @Test("Открытие «Проектов» закрывает консоль")
    func projectsHideConsole() {
        let state = makeState()
        state.consoleVisible = true
        state.showGoal = true
        #expect(!state.consoleVisible)
        #expect(state.showGoal)
    }

    @Test("Открытие консоли не меняет левый сайдбар ни в одну сторону")
    func consoleKeepsLeftSidebar() {
        let state = makeState()
        state.sidebarVisible = true
        state.consoleVisible = true
        #expect(state.sidebarVisible, "консоль больше не прячет левый сайдбар (владелец 17.12)")
        state.consoleVisible = false
        state.sidebarVisible = false
        state.consoleVisible = true
        #expect(!state.sidebarVisible, "консоль не открывает закрытый сайдбар")
        state.sidebarVisible = true
        #expect(state.consoleVisible, "открытие сайдбара не закрывает консоль")
    }

    @Test("Закрытие одной панели не открывает другую")
    func closingDoesNotOpenTheOther() {
        let state = makeState()
        state.consoleVisible = true
        state.consoleVisible = false
        #expect(!state.showGoal)
        state.showGoal = true
        state.showGoal = false
        #expect(!state.consoleVisible)
    }

    @Test("Переход к консоли сохраняет место панели и независимый левый сайдбар")
    func switchingPreservesLayoutPreferences() {
        let defaults = TestDefaults("right-sidebar-preferences")
        defaults.set(true, forKey: LayoutState.showGoalKey)
        defaults.set(ConsolePlacement.bottomPanel.rawValue, forKey: LayoutState.consolePlacementKey)
        let state = AppState(defaults: defaults)
        state.sidebarVisible = false
        state.showTerminal = true
        #expect(state.showGoal)
        #expect(state.consolePlacement == .bottomPanel)

        state.consoleVisible.toggle()
        #expect(!defaults.bool(forKey: LayoutState.showGoalKey))
        #expect(!state.sidebarVisible)
        #expect(state.showTerminal)
        #expect(state.consolePlacement == .bottomPanel)

        state.showGoal.toggle()
        #expect(defaults.bool(forKey: LayoutState.showGoalKey))
        #expect(!state.consoleVisible)
    }

    @Test("Наблюдение не видит обе правые панели одновременно", arguments: [true, false])
    func observedSwitchIsAtomic(projectsFirst: Bool) {
        let state = makeState()
        state.showGoal = projectsFirst
        state.consoleVisible = !projectsFirst
        let witness = SidebarObservationWitness()
        witness.observe(state, console: true)
        witness.observe(state, console: false)
        if projectsFirst { state.consoleVisible.toggle() }
        else { state.showGoal.toggle() }
        #expect(state.showGoal == !projectsFirst)
        #expect(state.consoleVisible == projectsFirst)
        #expect(!witness.bothVisible)
    }
}

@MainActor
private final class SidebarObservationWitness {
    private(set) var bothVisible = false

    /// - Input: состояние окна и наблюдаемая правая панель.
    /// - Output: зафиксированная промежуточная видимость обеих панелей.
    /// - What: имитирует потребителей, подписанных на разные части раскладки.
    /// - Dependencies: Observation, MainActor.
    func observe(_ state: AppState, console: Bool) {
        withObservationTracking {
            _ = console ? state.consoleVisible : state.showGoal
        } onChange: { [weak self, weak state] in
            MainActor.assumeIsolated {
                guard let state, state.showGoal, state.consoleVisible else { return }
                self?.bothVisible = true
            }
        }
    }
}
