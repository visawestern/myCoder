import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Выход из приложения при живой генерации/активной цели и честная пауза
/// целей после перезапуска (owner report 2026-12-07): цель не должна
/// показываться «Выполняется», когда ничего не выполняется.
@Suite("App termination — пауза/остановка целей при выходе и запуске")
struct AppTerminationLogicTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-term-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func goal(state: UserGoal.State, title: String = "Цель") -> UserGoal {
        UserGoal(id: UUID(), title: title, plan: [], state: state,
                 createdAt: Date(), updatedAt: Date())
    }

    // MARK: - Confirmation decision

    @Test("Подтверждение нужно только при живой работе")
    func needsConfirmationMatrix() {
        #expect(!AppTerminationLogic.needsConfirmation(isStreaming: false, activeGoalCount: 0))
        #expect(AppTerminationLogic.needsConfirmation(isStreaming: true, activeGoalCount: 0))
        #expect(AppTerminationLogic.needsConfirmation(isStreaming: false, activeGoalCount: 1))
        #expect(AppTerminationLogic.needsConfirmation(isStreaming: true, activeGoalCount: 3))
    }

    // MARK: - Applying the choice

    @Test("Диалог выхода без кнопки паузы: только остановка и отмена")
    func alertHasNoPauseButton() {
        // Owner 2026-12-08: «Пауза и выйти» дублировала «Остановить и выйти» —
        // обе ставили цели на паузу, разница была лишь в отметке-причине.
        let ru = AppTerminationLogic.alertText(activeGoalCount: 1, isStreaming: true, language: .russian)
        #expect(ru.stopTitle == "Остановить и выйти")
        #expect(ru.cancelTitle == "Отмена")
        #expect(!ru.message.contains("Пауза и выйти"))

        let en = AppTerminationLogic.alertText(activeGoalCount: 1, isStreaming: true, language: .english)
        #expect(en.stopTitle == "Stop and quit")
        #expect(!en.message.contains("Pause and quit"))

        #expect(ru.actions.map(\.title) == ["Остановить и выйти", "Отмена"])
        #expect(en.actions.map(\.title) == ["Stop and quit", "Cancel"])
        for text in [ru, en] {
            #expect(text.actions.map(\.choice) == [.stop, .cancel])
            #expect(text.choice(firstButtonSelected: true) == .stop)
            #expect(text.choice(firstButtonSelected: false) == .cancel)
        }
    }

    @Test("Остановка: активные цели на паузе с причиной")
    func applyStop() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let active = goal(state: .active)
        try GoalStore.save([active], homeDirectory: home)

        let changed = AppTerminationLogic.apply(
            choice: .stop, homeDirectory: home, stoppedReason: "Остановлено при выходе")
        #expect(changed == 1)
        let reloaded = GoalStore.load(homeDirectory: home).first
        #expect(reloaded?.state == .paused)
        #expect(reloaded?.lastError == "Остановлено при выходе")
    }

    @Test("Отмена ничего не меняет")
    func applyCancelNoOp() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let active = goal(state: .active)
        try GoalStore.save([active], homeDirectory: home)

        let changed = AppTerminationLogic.apply(
            choice: .cancel, homeDirectory: home, stoppedReason: "x")
        #expect(changed == 0)
        #expect(GoalStore.load(homeDirectory: home).first?.state == .active)
    }

    // MARK: - Launch pause

    @Test("Запуск: активные цели честно паузатся с причиной перезапуска")
    func launchPausePausesActiveGoals() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let active = goal(state: .active)
        let paused = goal(state: .paused)
        try GoalStore.save([active, paused], homeDirectory: home)

        let changed = GoalStore.pauseActiveGoalsForLaunch(
            homeDirectory: home, reason: "Прервана перезапуском приложения")
        #expect(changed == 1)
        let goals = GoalStore.load(homeDirectory: home)
        let reloadedActive = goals.first(where: { $0.id == active.id })
        #expect(reloadedActive?.state == .paused)
        #expect(reloadedActive?.lastError == "Прервана перезапуском приложения")
        #expect(goals.first(where: { $0.id == paused.id })?.state == .paused)
        #expect(goals.first(where: { $0.id == paused.id })?.lastError == nil)
    }

    @Test("Запуск без активных целей ничего не пишет")
    func launchPauseNoActiveNoWrite() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try GoalStore.save([goal(state: .paused)], homeDirectory: home)
        let changed = GoalStore.pauseActiveGoalsForLaunch(
            homeDirectory: home, reason: "Прервана перезапуском приложения")
        #expect(changed == 0)
    }
}
