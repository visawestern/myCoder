import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Авто-цикл цели должен продолжаться без жёсткого общего лимита, пока план
/// движется; maxAutoContinues применяется ТОЛЬКО к безрезультатным попыткам
/// (ошибки/застревание) — директива 2026-11-09.
@MainActor
@Suite("ЦЕЛЬ — политика авто-продолжения")
struct GoalCyclePolicyTests {

    private func item(_ title: String, _ status: UserGoal.PlanItem.Status) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status)
    }

    @Test("Прогресс есть, когда done стало больше")
    func progressedDetectsNewDoneSteps() {
        let before = [item("Шаг 1", .todo), item("Шаг 2", .todo)]
        let after = [item("Шаг 1", .done), item("Шаг 2", .inProgress)]
        #expect(GoalCyclePolicy.progressed(from: before, to: after))
    }

    @Test("Прогресса нет, когда done не прибавилось")
    func noProgressWhenDoneUnchanged() {
        let before = [item("Шаг 1", .inProgress), item("Шаг 2", .todo)]
        let after = [item("Шаг 1", .inProgress), item("Шаг 2", .inProgress)]
        #expect(!GoalCyclePolicy.progressed(from: before, to: after))
    }

    @Test("Пустой план → прогресса нет")
    func emptyPlanHasNoProgress() {
        #expect(!GoalCyclePolicy.progressed(from: [], to: []))
    }

    @Test("Лимит безрезультатных попыток: 5, стоп после N подряд")
    func stopsAfterConsecutiveFailures() {
        // Директива: ограничение на 5 попыток при ОШИБКЕ ответа модели
        // (503/401 и т.п.) — не при отсутствии прогресса плана.
        #expect(GoalCyclePolicy.maxConsecutiveFailures == 5)
        let max = GoalCyclePolicy.maxConsecutiveFailures
        #expect(max > 0)
        #expect(!GoalCyclePolicy.shouldStopAfterNoProgress(failureCount: max - 1))
        #expect(GoalCyclePolicy.shouldStopAfterNoProgress(failureCount: max))
        #expect(GoalCyclePolicy.shouldStopAfterNoProgress(failureCount: max + 1))
    }

    @Test("Ошибочный ответ модели опознаётся как безрезультатная попытка")
    func failedTurnDetectsModelErrors() {
        #expect(GoalCyclePolicy.isFailedTurn(answer: "Error: HTTP 503 Service Unavailable"))
        #expect(GoalCyclePolicy.isFailedTurn(answer: "Error: HTTP 401 Unauthorized"))
        #expect(GoalCyclePolicy.isFailedTurn(answer: "Error: transport failed"))
        // Нормальный ответ модели — НЕ безрезультатная попытка, даже если
        // план не изменился: цикл продолжается, пока не прозвучит complete.
        #expect(!GoalCyclePolicy.isFailedTurn(answer: "Анализ завершён. Вот доказательства…"))
        #expect(!GoalCyclePolicy.isFailedTurn(answer: "{\"complete\": true, \"notDone\": []}"))
    }

    @Test("Аварийно остановленный/пустой ход — безрезультатная попытка")
    func failedTurnDetectsStoppedOrEmptyAnswer() {
        // «Генерация остановлена» во всех языках приложения: такой ход не
        // несёт результата и не должен давать авто-продолжению работать
        // бесконечно (инцидент 2026-12-07: цикл «Продолжай по плану»
        // молотил ~40 минут после отмены хода).
        #expect(GoalCyclePolicy.isFailedTurn(answer: "Генерация остановлена"))
        #expect(GoalCyclePolicy.isFailedTurn(answer: "Generation stopped"))
        #expect(GoalCyclePolicy.isFailedTurn(answer: "生成已停止"))
        #expect(GoalCyclePolicy.isFailedTurn(answer: ""))
        #expect(GoalCyclePolicy.isFailedTurn(answer: "   \n  "))
    }

    @Test("Причина остановки при пропаже чата задана отдельно от стагнации")
    func chatMissingReasonIsPresent() {
        #expect(!GoalCyclePolicy.chatMissingReason.isEmpty)
        #expect(GoalCyclePolicy.chatMissingReason != GoalCyclePolicy.stallReason)
    }

    @Test("Успех сбрасывает счётчик безрезультатных попыток")
    func successResetsFailureCount() {
        #expect(GoalCyclePolicy.success(afterFailureCount: 2) == 0)
        #expect(GoalCyclePolicy.failure(afterFailureCount: 0) == 1)
        #expect(GoalCyclePolicy.failure(afterFailureCount: 3) == 4)
    }

    @Test("Причина стагнации существует и читаема")
    func stallReasonIsPresent() {
        #expect(!GoalCyclePolicy.stallReason.isEmpty)
    }
}

/// «Звоночек» в списке чатов: чат ждёт решения пользователя (одобрение
/// инструмента или вопрос). Если проект скрыт — мигает сам проект.
@MainActor
@Suite("Сайдбар — звоночек внимания")
struct SidebarAttentionLogicTests {

    @Test("Чат требует внимания при ожидающем одобрении")
    func approvalMarksChatAttention() {
        #expect(SidebarAttentionLogic.chatNeedsAttention(
            sessionID: "s1", pendingApprovalCount: 1, pendingQuestionSessionID: nil))
        #expect(!SidebarAttentionLogic.chatNeedsAttention(
            sessionID: "s1", pendingApprovalCount: 0, pendingQuestionSessionID: nil))
    }

    @Test("Чат требует внимания, когда ему задан вопрос")
    func pendingQuestionMarksChatAttention() {
        #expect(SidebarAttentionLogic.chatNeedsAttention(
            sessionID: "s1", pendingApprovalCount: 0, pendingQuestionSessionID: "s1"))
        #expect(!SidebarAttentionLogic.chatNeedsAttention(
            sessionID: "s1", pendingApprovalCount: 0, pendingQuestionSessionID: "s2"))
    }

    @Test("Проект требует внимания, если хотя бы один его чат ждёт решения")
    func projectAttentionFollowsChildren() {
        #expect(SidebarAttentionLogic.projectNeedsAttention(hasAttention: true))
        #expect(!SidebarAttentionLogic.projectNeedsAttention(hasAttention: false))
    }
}

/// Пользовательский Stop — не «ошибка с повтором»: авто-цикл цели обязан
/// встать на паузу сразу, а не дожигать продолжения «Продолжай по плану»
/// (live 2026-12-08: чат N3, повторные продолжения после каждой остановки).
@Suite("GoalCyclePolicy — остановленный пользователем ход")
struct GoalStoppedTurnTests {

    @Test("маркеры остановки распознаются на русском и английском")
    func stoppedMarkersRecognized() {
        #expect(GoalCyclePolicy.isStoppedTurn(answer: "Генерация остановлена"))
        #expect(GoalCyclePolicy.isStoppedTurn(answer: "Generation stopped"))
        #expect(GoalCyclePolicy.isStoppedTurn(answer: "  Генерация остановлена \n"))
    }

    @Test("обычный ответ остановкой не считается")
    func normalAnswerIsNotStopped() {
        #expect(!GoalCyclePolicy.isStoppedTurn(answer: "Готово: реализована команда add"))
        #expect(!GoalCyclePolicy.isStoppedTurn(answer: ""))
        #expect(!GoalCyclePolicy.isStoppedTurn(answer: "Error: 503"))
    }

    @Test("остановленный ход по-прежнему безрезультатный для прочих потребителей")
    func stoppedStillCountsAsFailed() {
        #expect(GoalCyclePolicy.isFailedTurn(answer: "Генерация остановлена"))
    }
}
