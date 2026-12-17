import Foundation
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
}
