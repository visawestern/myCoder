import Foundation

import MyCoderCore
import MyCoderStorage
/// Политика авто-продолжения цикла цели (директива 2026-11-09):
/// жёсткий общий лимит итераций НЕ применяется, пока план движется
/// (появляются done-шаги). Лимит действует только на безрезультатные
/// попытки — когда после продолжения план не изменился (модель буксует,
/// ошибки, пустые ответы).
package enum GoalCyclePolicy {

    /// Сколько БЕЗРЕЗУЛЬТАТНЫХ продолжений подряд допустимо, прежде чем
    /// цикл остановится (защита от зацикливания на ошибках). Директива
    /// 2026-11-09: ограничение на 5 попыток при ОШИБКЕ ответа модели
    /// (503/401 и т.п.) — НЕ при отсутствии прогресса плана, когда модель
    /// отвечает нормально.
    package static let maxConsecutiveFailures = 5

    /// Ошибочный ответ модели (HTTP-ошибка, транспортная ошибка), пустое
    /// или аварийно остановленное поколение — «безрезультатная попытка»: к
    /// ней применяется лимит. Нормальный ответ модели (даже если план не
    /// изменился) безрезультатным не считается.
    /// Аварийно остановленный ход — тоже безрезультатная попытка: иначе
    /// авто-продолжение «Продолжай по плану» крутится бесконечно
    /// (инцидент 2026-12-07: после отмены хода цель молотила ~40 минут).
    /// Отдельный список на всех языках приложения: строки идут из
    /// `locGenerationStopped` дословно.
    package static let stoppedTurnMarkers = [
        "generation stopped",
        "генерация остановлена",
        "generación detenida",
        "génération arrêtée",
        "generierung gestoppt",
        "生成已停止",
        "生成が停止しました",
        "생성 중지됨",
        "geração parada",
        "تم إيقاف التوليد",
    ]

    /// - Input: `answer` — финальный текст ответа модели.
    /// - Output: true, если ход не дал результата: ошибка, пустота или
    ///   аварийная остановка генерации.
    /// - What: `Error:` — транспортные/HTTP ошибки; маркеры остановки —
    ///   отменённый ход; пустышка — сорванный до первого токена ход.
    /// - Dependencies: нет.
    package static func isFailedTurn(answer: String) -> Bool {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if trimmed.hasPrefix("Error:") { return true }
        return isStoppedTurn(answer: answer)
    }

    /// Ход остановлен пользователем (Stop): генерация прервана вручную,
    /// а не провайдером. Такой ход — не «ошибка с повтором», а команда
    /// «стоп»: авто-цикл обязан встать на паузу сразу, а не дожигать
    /// лимит продолжений (live 2026-12-08: «Продолжай» ×5 после Stop).
    ///
    /// - Input: `answer` — финальный текст ответа модели.
    /// - Output: true при точном маркере остановки на любом языке.
    /// - What: сверяет обрезанный текст с `stoppedTurnMarkers`.
    /// - Dependencies: нет.
    package static func isStoppedTurn(answer: String) -> Bool {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return stoppedTurnMarkers.contains(trimmed.lowercased())
    }

    /// Прогресс есть, если выполненных шагов стало больше.
    /// - Input: `before` — [UserGoal.PlanItem], `after` — [UserGoal.PlanItem]
    /// - Output: Bool
    /// - What: Прогресс есть, если выполненных шагов стало больше.
    /// - Dependencies: `UserGoal`, `PlanItem`
    package static func progressed(from before: [UserGoal.PlanItem], to after: [UserGoal.PlanItem]) -> Bool {
        let doneBefore = before.filter { $0.status == .done }.count
        let doneAfter = after.filter { $0.status == .done }.count
        return doneAfter > doneBefore
    }

    /// Остановиться после `failureCount` безрезультатных попыток подряд.
    /// - Input: `failureCount` — Int
    /// - Output: Bool
    /// - What: Остановиться после `failureCount` безрезультатных попыток подряд.
    /// - Dependencies: нет
    package static func shouldStopAfterNoProgress(failureCount: Int) -> Bool {
        failureCount >= maxConsecutiveFailures
    }

    /// Успешная итерация (есть прогресс) сбрасывает счётчик.
    /// - Input: `count` — Int
    /// - Output: Int
    /// - What: Успешная итерация (есть прогресс) сбрасывает счётчик.
    /// - Dependencies: нет
    package static func success(afterFailureCount count: Int) -> Int {
        0
    }

    /// Безрезультатная итерация увеличивает счётчик.
    /// - Input: `count` — Int
    /// - Output: Int
    /// - What: Безрезультатная итерация увеличивает счётчик.
    /// - Dependencies: нет
    package static func failure(afterFailureCount count: Int) -> Int {
        count + 1
    }

    /// С какой пометкой цель остаётся после исчерпания лимита безрезультатных
    /// попыток: честно — поставлена на паузу с причиной, а не «висит» в
    /// active, будто продолжается.
    package static let stallReason =
        "Превышен лимит безрезультатных проверок. Подтвердите выполнение или продолжите вручную."

    /// Причина паузы, когда чат, в котором работает цель, удалён: цель
    /// не может продолжиться и не должна молотить авто-продолжением.
    package static let chatMissingReason =
        "Чат, в котором работает цель, удалён или недоступен. Цель поставлена на паузу."

    /// Причина паузы при остановке генерации пользователем (Stop):
    /// пользовательское «стоп» — не повод для авто-продолжения.
    package static let userStoppedReason =
        "Остановлено пользователем. Цель поставлена на паузу."

    /// Что делать с активной целью после завершения хода.
    package enum GoalVerificationDecision: Equatable {
        /// Активной цели нет — нечего проверять.
        case noGoal
        /// План целиком выполнен: цель закрывается сразу, без верификации.
        case closeGoal
        /// Обычная проверка плана внутренней моделью.
        case verify
    }

    /// - Input: есть ли активная цель и выполнен ли её план целиком.
    /// - Output: решение `GoalVerificationDecision`.
    /// - What: полностью выполненный план не должен навсегда оставаться
    ///   `active` (дефект 2026-12-09: единственная запись `done` стояла после
    ///   guard'а `!isComplete`) и не должен крутить вечный цикл продолжений.
    /// - Dependencies: нет (чистая функция).
    package static func verificationDecision(hasActiveGoal: Bool,
                                     planIsComplete: Bool) -> GoalVerificationDecision {
        guard hasActiveGoal else { return .noGoal }
        return planIsComplete ? .closeGoal : .verify
    }
}

/// Источник «звоночка»: когда чат ждёт решения пользователя — одобрение
/// инструмента или ответ на вопрос. Используется сайдбаром для моргающей
/// подсветки чата (а если проект скрыт — самого проекта).
package enum SidebarAttentionLogic {

    /// - Input: id сессии, число pending approval, сессия с вопросом.
    /// - Output: true, если чат ждёт пользователя.
    /// - What: attention при непустых approval или ожидающем вопросе.
    /// - Dependencies: нет.
    package static func chatNeedsAttention(sessionID: String,
                                   pendingApprovalCount: Int,
                                   pendingQuestionSessionID: String?) -> Bool {
        if pendingApprovalCount > 0 {
            return true
        }
        if let pendingQuestionSessionID, !pendingQuestionSessionID.isEmpty {
            return pendingQuestionSessionID == sessionID
        }
        return false
    }

    /// - Input: `hasAttention` — есть ли внимание у чатов.
    /// - Output: тот же флаг.
    /// - What: pass-through для уровня проекта.
    /// - Dependencies: нет.
    package static func projectNeedsAttention(hasAttention: Bool) -> Bool {
        hasAttention
    }
}
