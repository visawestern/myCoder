import Foundation

import MyCoderCore
import MyCoderStorage
/// Автономный запуск цели (директива 2026-11-09): «Старт» не просто меняет
/// статус — приложение отправляет полный промпт цели в чат как юзер (тот
/// же send-путь с контекстом), а после каждого ответа проверяет прогресс и
/// продолжает цикл, пока цель не выполнена.
package enum GoalRunner {

    /// Сообщение, которое уходит в чат от «юзера» при старте цели — ровно
    /// тот полный промпт, который показан в GoalPromptView.
    ///
    /// - Input: goal and UI language.
    /// - Output: launch user-message text.
    /// - What: delegates to GoalPromptBuilder.fullPrompt so the shown prompt
    ///   and the sent prompt stay identical.
    /// - Dependencies: GoalPromptBuilder.
    package static func launchMessage(goal: UserGoal, language: AppLanguage) -> String {
        GoalPromptBuilder.fullPrompt(goal: goal, language: language)
    }

    /// Обновление плана по вердикту адвоката дьявола:
    /// - complete → все шаги done;
    /// - иначе: шаги, которых нет в `notDone`, считаются подтверждённо
    ///   выполненными (done), шаги из `notDone` — текущей работой
    ///   (in_progress), а blocked остаётся blocked.
    /// - Input: `plan` — [UserGoal.PlanItem], `verdict` — GoalVerdict
    /// - Output: [UserGoal.PlanItem]
    /// - What: Обновление плана по вердикту адвоката дьявола: - complete → все шаги done; - иначе: шаги, которых нет в `notDone`, считаются подтверждённо выполненными (done), шаги из `notDone` — текущей работой (in_progress), а blocked остаётся blocked.
    /// - Dependencies: `UserGoal`, `PlanItem`, `GoalVerdict`
    package static func updatedPlan(_ plan: [UserGoal.PlanItem], verdict: GoalVerdict) -> [UserGoal.PlanItem] {
        if verdict.complete {
            return plan.map(deeplyDone)
        }
        let notDone = Set(verdict.notDone)
        return plan.map { item in
            var copy = item
            if notDone.contains(copy.title) {
                if copy.status == .todo {
                    copy.status = .inProgress
                }
                // Подшаги неготового пункта вердикт не трогает: они — его
                // текущая работа, а не подтверждённое выполнение.
            } else if copy.status == .todo || copy.status == .inProgress {
                // Blocked is NOT "done": a model that omits a blocked step
                // from notDone must not make the step disappear as completed.
                copy = deeplyDone(copy)
            }
            return copy
        }
    }

    /// Пункт и все его подшаги — done (note сбрасывается рекурсивно).
    /// - Input: `item` — UserGoal.PlanItem
    /// - Output: UserGoal.PlanItem
    /// - What: Пункт и все его подшаги — done (note сбрасывается рекурсивно).
    /// - Dependencies: `UserGoal`, `PlanItem`
    private static func deeplyDone(_ item: UserGoal.PlanItem) -> UserGoal.PlanItem {
        var copy = item
        copy.status = .done
        copy.note = nil
        copy.subtasks = copy.subtasks.map(deeplyDone)
        return copy
    }

    /// Стоит ли продолжать авто-цикл после вердикта.
    /// - Input: `verdict` — GoalVerdict
    /// - Output: Bool
    /// - What: Стоит ли продолжать авто-цикл после вердикта.
    /// - Dependencies: `GoalVerdict`
    package static func shouldContinue(after verdict: GoalVerdict) -> Bool {
        !verdict.complete
    }
}

/// Отправка «как юзер»: пишет сообщение в текущий чат через тот же путь,
/// что и обычная отправка (`apiSendRequested`), чтобы собрался полный
/// контекст и модель получила итоговый пакет.
package enum GoalLauncher {

    /// Помечает цель активной и просит отправить её стартовый промпт через
    /// обычный send-путь (обработчик `apiSendRequested` в ChatPanelView).
    /// Возвращает `false`, если цель не найдена или уже выполнена.
    @discardableResult
    /// - Input: `goalID` — UUID, `homeDirectory` — URL, `language` — AppLanguage, `fallbackChatID` — String?
    /// - Output: Bool
    /// - What: Помечает цель активной и просит отправить её стартовый промпт через обычный send-путь (обработчик `apiSendRequested` в ChatPanelView). Возвращает `false`, если цель не найдена или уже выполнена.
    /// - Dependencies: `AppLanguage`, `GoalStore.load`, `GoalStore.upsert`, `GoalService.notifyChanged`, `GoalStore.setState`, `GoalRunner.launchMessage`
    package static func launch(goalID: UUID,
                       homeDirectory: URL,
                       language: AppLanguage,
                       fallbackChatID: String?,
                       owner: AppEnvironment? = nil,
                       mayLaunch: (String?) -> Bool = { _ in true }) -> Bool {
        guard let goal = GoalStore.load(homeDirectory: homeDirectory).first(where: { $0.id == goalID }),
              goal.state != .done else {
            return false
        }
        // A project-scoped or legacy goal becomes bound to the chat it is
        // launched into. Without this, a chatID-less goal would remain
        // project-wide and keep appearing in every chat of the project
        // (user directive 2026-11-13: a goal never jumps between chats).
        // Bind FIRST, then set the state: the upsert carries the old goal
        // value and would otherwise overwrite the freshly-active state.
        let chatID = normalized(goal.chatID) ?? normalized(fallbackChatID)
        guard mayLaunch(chatID) else { return false }
        if normalized(goal.chatID) == nil, let chatID {
            var bound = goal
            bound.chatID = chatID
            bound.updatedAt = Date()
            _ = try? GoalStore.upsert(bound, homeDirectory: homeDirectory)
            GoalService.notifyChanged()
        }
        _ = try? GoalStore.setState(id: goal.id, state: .active, homeDirectory: homeDirectory)
        let message = GoalRunner.launchMessage(goal: goal, language: language)
        var userInfo: [AnyHashable: Any] = ["message": message]
        // Пометка запуска цели: обработчик откладывает её до пустой очереди
        // (директива 2026-12-05), а не встаёт в очередь поверх текущей работы.
        userInfo["goalLaunch"] = true
        if let chatID {
            userInfo["chatId"] = chatID
        }
        NotificationCenter.default.post(
            name: Notification.Name("apiSendRequested"),
            object: owner,
            userInfo: userInfo
        )
        return true
    }

    /// - Input: `value` — строка или nil.
    /// - Output: trimmed-строка или nil, если пусто.
    /// - What: нормализует необязательный текст.
    /// - Dependencies: нет.
    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
