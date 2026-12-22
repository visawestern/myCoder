import Foundation

import MyCoderCore
import MyCoderStorage
/// Решение при выходе из приложения (owner report 2026-12-07): если идёт
/// генерация и/или активна цель, выход сначала спрашивает пользователя.
/// Отдельной кнопки «Пауза и выйти» больше нет (owner 2026-12-08): остановка
/// и так ставит цели на паузу — разница была только в отметке-причине.
package enum AppTerminationLogic {

    /// Выбор пользователя в диалоге выхода.
    package enum Choice: Equatable, Sendable {
        /// Остановка: цели на паузу с причиной в `lastError` — видно, чем всё кончилось.
        case stop
        /// Отмена выхода.
        case cancel
    }

    /// Нужно ли спрашивать перед выходом.
    ///
    /// - Input: идёт ли генерация; сколько активных целей.
    /// - Output: true при живой работе или активных целях.
    /// - What: без работы выход мгновенный, как раньше.
    /// - Dependencies: нет.
    package static func needsConfirmation(isStreaming: Bool, activeGoalCount: Int) -> Bool {
        isStreaming || activeGoalCount > 0
    }

    /// Причина паузы при перезапуске (lastError цели).
    ///
    /// - Input: язык интерфейса.
    /// - Output: текст причины.
    /// - What: одна строка на RU/EN; живёт в сервисе, а не во вью.
    /// - Dependencies: нет.
    package static func launchPauseReason(language: AppLanguage) -> String {
        language == .russian
            ? "Прервана перезапуском приложения"
            : "Interrupted by app restart"
    }

    /// Причина остановки при выходе (lastError цели).
    ///
    /// - Input: язык интерфейса.
    /// - Output: текст причины.
    /// - What: одна строка на RU/EN.
    /// - Dependencies: нет.
    package static func stoppedOnExitReason(language: AppLanguage) -> String {
        language == .russian
            ? "Остановлено при выходе из приложения"
            : "Stopped on app exit"
    }

    package struct AlertAction: Equatable, Sendable {
        package let title: String
        package let choice: Choice
    }

    /// Тексты диалога выхода.
    package struct AlertText: Equatable, Sendable {
        package var title: String
        package var message: String
        package var stopTitle: String
        package var cancelTitle: String

        package var actions: [AlertAction] {
            [AlertAction(title: stopTitle, choice: .stop), AlertAction(title: cancelTitle, choice: .cancel)]
        }

        /// - Input: whether the sheet returned its first-button response.
        /// - Output: confirmed stop, or cancel for all other responses.
        /// - What: only the explicit first button can confirm termination.
        /// - Dependencies: actions.
        package func choice(firstButtonSelected: Bool) -> Choice {
            firstButtonSelected ? (actions.first?.choice ?? .cancel) : .cancel
        }

        package init(title: String, message: String, stopTitle: String, cancelTitle: String) {
            self.title = title
            self.message = message
            self.stopTitle = stopTitle
            self.cancelTitle = cancelTitle
        }
    }

    /// Тексты диалога выхода на языке интерфейса.
    ///
    /// - Input: число активных целей; идёт ли генерация; язык.
    /// - Output: заголовок, тело и названия кнопок.
    /// - What: собирается здесь, чтобы делегат приложения оставался тонким.
    /// - Dependencies: нет.
    package static func alertText(activeGoalCount: Int, isStreaming: Bool,
                          language: AppLanguage) -> AlertText {
        if language == .russian {
            var lines: [String] = []
            if isStreaming { lines.append("Идёт генерация ответа.") }
            if activeGoalCount > 0 { lines.append("Активных целей: \(activeGoalCount).") }
            lines.append("«Остановка» поставит цели на паузу с отметкой о выходе из приложения.")
            return AlertText(
                title: "Выйти из myCoder?",
                message: lines.joined(separator: " "),
                stopTitle: "Остановить и выйти",
                cancelTitle: "Отмена")
        }
        var lines: [String] = []
        if isStreaming { lines.append("An answer is still generating.") }
        if activeGoalCount > 0 { lines.append("Active goals: \(activeGoalCount).") }
        lines.append("\"Stop\" pauses goals with an exit note.")
        return AlertText(
            title: "Quit myCoder?",
            message: lines.joined(separator: " "),
            stopTitle: "Stop and quit",
            cancelTitle: "Cancel")
    }

    /// Применяет выбор диалога к стору целей.
    ///
    /// - Input: выбор; домашний каталог стора; причина остановки; менеджер файлов.
    /// - Output: число поставленных на паузу целей (0 при отмене).
    /// - What: `.stop` — пауза целей с причиной в `lastError`;
    ///   `.cancel` — стор не трогается. Генерацию останавливает вызывающий.
    /// - Dependencies: `GoalStore.pauseActiveGoals`.
    @discardableResult
    package static func apply(choice: Choice, homeDirectory: URL, stoppedReason: String,
                      fileManager: FileManager = .default) -> Int {
        switch choice {
        case .cancel:
            return 0
        case .stop:
            return GoalStore.pauseActiveGoals(
                homeDirectory: homeDirectory, reason: stoppedReason, fileManager: fileManager)
        }
    }
}
