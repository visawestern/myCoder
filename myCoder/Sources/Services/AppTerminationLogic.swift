import Foundation

/// Решение при выходе из приложения (owner report 2026-12-07): если идёт
/// генерация и/или активна цель, выход сначала спрашивает пользователя —
/// пауза или остановка. Тихий выход оставлял цель в ложном «Выполняется».
enum AppTerminationLogic {

    /// Выбор пользователя в диалоге выхода.
    enum Choice: Equatable, Sendable {
        /// Пауза целей и обычный выход (цели можно продолжить).
        case pause
        /// Остановка: пауза с причиной в `lastError` — видно, чем всё кончилось.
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
    static func needsConfirmation(isStreaming: Bool, activeGoalCount: Int) -> Bool {
        isStreaming || activeGoalCount > 0
    }

    /// Причина паузы при перезапуске (lastError цели).
    ///
    /// - Input: язык интерфейса.
    /// - Output: текст причины.
    /// - What: одна строка на RU/EN; живёт в сервисе, а не во вью.
    /// - Dependencies: нет.
    static func launchPauseReason(language: AppLanguage) -> String {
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
    static func stoppedOnExitReason(language: AppLanguage) -> String {
        language == .russian
            ? "Остановлено при выходе из приложения"
            : "Stopped on app exit"
    }

    /// Тексты диалога выхода.
    struct AlertText: Equatable, Sendable {
        var title: String
        var message: String
        var pauseTitle: String
        var stopTitle: String
        var cancelTitle: String
    }

    /// Тексты диалога выхода на языке интерфейса.
    ///
    /// - Input: число активных целей; идёт ли генерация; язык.
    /// - Output: заголовок, тело и названия кнопок.
    /// - What: собирается здесь, чтобы делегат приложения оставался тонким.
    /// - Dependencies: нет.
    static func alertText(activeGoalCount: Int, isStreaming: Bool,
                          language: AppLanguage) -> AlertText {
        if language == .russian {
            var lines: [String] = []
            if isStreaming { lines.append("Идёт генерация ответа.") }
            if activeGoalCount > 0 { lines.append("Активных целей: \(activeGoalCount).") }
            lines.append("«Пауза» оставит цели для продолжения при следующем запуске, «Остановка» завершит их с отметкой.")
            return AlertText(
                title: "Выйти из myCoder?",
                message: lines.joined(separator: " "),
                pauseTitle: "Пауза и выйти",
                stopTitle: "Остановить и выйти",
                cancelTitle: "Отмена")
        }
        var lines: [String] = []
        if isStreaming { lines.append("An answer is still generating.") }
        if activeGoalCount > 0 { lines.append("Active goals: \(activeGoalCount).") }
        lines.append("\"Pause\" keeps goals resumable next launch; \"Stop\" ends them with a note.")
        return AlertText(
            title: "Quit myCoder?",
            message: lines.joined(separator: " "),
            pauseTitle: "Pause and quit",
            stopTitle: "Stop and quit",
            cancelTitle: "Cancel")
    }

    /// Применяет выбор диалога к стору целей.
    ///
    /// - Input: выбор; домашний каталог стора; причина остановки; менеджер файлов.
    /// - Output: число поставленных на паузу целей (0 при отмене).
    /// - What: `.pause` — без причины; `.stop` — с причиной в `lastError`;
    ///   `.cancel` — стор не трогается. Генерацию останавливает вызывающий.
    /// - Dependencies: `GoalStore.pauseActiveGoals`.
    @discardableResult
    static func apply(choice: Choice, homeDirectory: URL, stoppedReason: String,
                      fileManager: FileManager = .default) -> Int {
        switch choice {
        case .cancel:
            return 0
        case .pause:
            return GoalStore.pauseActiveGoals(
                homeDirectory: homeDirectory, reason: nil, fileManager: fileManager)
        case .stop:
            return GoalStore.pauseActiveGoals(
                homeDirectory: homeDirectory, reason: stoppedReason, fileManager: fileManager)
        }
    }
}
