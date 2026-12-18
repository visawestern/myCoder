import Foundation

import MyCoderCore
import MyCoderStorage
/// Чистая логика финализации целей (директива владельца 2026-11-14).
///
/// Когда обычная цель выполнена, приложение не просто останавливается:
/// последним действием автоматически создаётся и запускается ИТОГОВАЯ
/// цель — проверка всего плана «адвокатом дьявола». Когда выполнена сама
/// итоговая цель, работа с целями останавливается полностью.
///
/// Модуль не знает о UI и хранилище: только решает, когда создавать
/// итоговую цель, и строит её (с текстом из директивы и скоупом
/// завершённой цели).
///
/// Входы: завершённая цель и контекст скоупа.
/// Выходы: решение «создавать ли финальную цель» и сама цель.
/// Зависимости: `UserGoal`, `GoalContext`.
package enum GoalFinalizationLogic {

    /// One observable step of goal finalization, independent of UI/ storage.
    /// The view executes these in order; tests assert the exact sequence.
    package enum Action: Equatable {
        /// Persist `.done` and notify the UI so pause/stop buttons reset.
        case markDoneAndNotify
        /// Upsert and launch the final devil's-advocate goal.
        case startFinal
        /// Final goal finished: stop everything and play the completion bell.
        case stopAllAndBell
    }

    /// Builds the ordered action list for a completed goal.
    ///
    /// - Input: the goal whose verdict was `complete`.
    /// - Output: the steps to execute, in order.
    /// - What: always resets the UI first, then either starts the final
    ///   verification goal or fully stops the goal flow.
    /// - Dependencies: `shouldStartFinal` (pure).
    package static func actions(for goal: UserGoal) -> [Action] {
        [.markDoneAndNotify,
         shouldStartFinal(goal: goal) ? .startFinal : .stopAllAndBell]
    }

    /// Фиксированный текст итоговой цели (директива владельца 2026-11-14).
    /// Создаётся автоматически при завершении обычной цели.
    package static let finalGoalTitle = """
    проверь каждый пункт плана на качество как адвокат дьявола сравнив результат проверки с ожидаемым результатом и если качество ниже 95 из 100 то предложить лучшее решение и исправлять пока качество не превысит 95 из 100 и пока весь план не будет отмечен прогрессом готовым с качеством больше 95 из 100 каждый пункт после чего план можно считать завершенным! не забывай что ты же все делаешь через TDD и все возможные тесты проверяя полученный результат с ожидаемым? так же ограничение на 600 строк кода в одном файле тоже действует а так же каждая функция должна быть модульной с комментариями о входных выходных параметрах и что она делает а так же от чего зависит + каждая функция должна быть модульной что бы ее можно было переносить куда угодно и отдельно править и проверять работу!
    """

    /// Нужно ли после завершения этой цели запустить итоговую проверку.
    ///
    /// - Parameter goal: завершённая цель.
    /// - Returns: `true` для обычной цели (создаём итоговую), `false` для
    ///   самой итоговой (цель останавливается полностью).
    /// - Input: `goal` — UserGoal
    /// - Output: Bool
    /// - What: Нужно ли после завершения этой цели запустить итоговую проверку.
    /// - Dependencies: `UserGoal`
    package static func shouldStartFinal(goal: UserGoal) -> Bool {
        !goal.isFinal
    }

    /// Создать итоговую цель по завершённой обычной.
    ///
    /// Наследует скоуп (проект/чат) завершённой цели, чтобы проверка не
    /// «уплывала» в другие чаты/проекты. Состояние — `pending`: запуск
    /// выполняется отдельно (`GoalLauncher.launch`).
    ///
    /// - Parameters:
    ///   - completed: завершённая обычная цель.
    ///   - context: контекст скоупа (fallback, если у цели его нет).
    /// - Returns: новая цель с `isFinal == true` и фиксированным текстом.
    /// - Input: `completed` — UserGoal, `context` — GoalContext
    /// - Output: UserGoal
    /// - What: Создать итоговую цель по завершённой обычной.
    /// - Dependencies: `UserGoal`, `GoalContext`
    package static func finalGoal(for completed: UserGoal, context: GoalContext) -> UserGoal {
        UserGoal(
            title: finalGoalTitle,
            state: .pending,
            isFinal: true,
            projectPath: completed.projectPath ?? normalized(context.projectPath),
            chatID: completed.chatID ?? normalized(context.chatID)
        )
    }

    /// Нормализация необязательного значения: `nil`/пробелы → `nil`.
    /// - Input: `value` — String?
    /// - Output: String?
    /// - What: Нормализация необязательного значения: `nil`/пробелы → `nil`.
    /// - Dependencies: нет
    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
