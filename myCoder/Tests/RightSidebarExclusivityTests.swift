import Foundation
import Testing
@testable import myCoder

/// Правая сторона окна: «Проекты» и консоль чата («звёздочка») — две разные
/// панели, одновременно их не бывает (требование владельца 2026-12-17).
@MainActor
@Suite("Правая панель: либо проекты, либо консоль")
struct RightSidebarExclusivityTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "right-sidebar-\(UUID().uuidString)")!)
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
