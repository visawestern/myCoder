import MyCoderCore

/// A display snapshot is only valid for the scope that was actually loaded.
/// SwiftUI may render the new context before its change handler reloads the store.
package struct GoalPanelSnapshot: Equatable {
    private let context: GoalContext
    private let selectedGoal: UserGoal?

    /// - Input: the requested context, goals in store order, and the plan healer.
    /// - Output: a scoped snapshot of the active or newest unfinished goal.
    /// - What: filters before healing, so another chat's checklist isn't loaded.
    /// - Dependencies: `GoalContextLogic.visibleGoals`.
    package init(
        context: GoalContext,
        goals: [UserGoal],
        healPlan: (UserGoal) -> [UserGoal.PlanItem]
    ) {
        self.context = context
        let visible = GoalContextLogic.visibleGoals(goals, context: context)
        var goal = visible.first { $0.state == .active } ?? visible.first { $0.state != .done }
        if var selected = goal {
            selected.plan = healPlan(selected)
            goal = selected
        }
        selectedGoal = goal
    }

    /// - Input: the current presentation context.
    /// - Output: a goal only if the last reload belongs to that context.
    /// - What: hides stale rows and their actions while the new chat is loading.
    /// - Dependencies: `GoalContext` equality.
    package func goal(in currentContext: GoalContext) -> UserGoal? {
        guard context == currentContext else { return nil }
        return selectedGoal
    }
}

/// A finished reply tagged with the chat whose message store supplied it.
/// The selected session and the loaded message store can change at different times.
package struct GoalPanelReply {
    private let sessionID: String
    private let text: String

    /// - Input: the owner of the loaded messages, and those messages in display order.
    /// - Output: the latest finished non-empty assistant reply for that owner, if any.
    /// - What: tags the text before it reaches the goal panel.
    /// - Dependencies: `Message`.
    package init?(sessionID: String, messages: [Message]) {
        guard let reply = messages.last(where: { $0.role == .assistant && $0.isFinished && !$0.content.isEmpty })
        else { return nil }
        self.sessionID = sessionID
        text = reply.content
    }

    /// - Input: the expanded panel's current context.
    /// - Output: the exact reply text, or empty if it belongs to another chat.
    /// - What: prevents a stale reply appearing in a newly selected goal's prompt.
    /// - Dependencies: `GoalContext.chatID`.
    fileprivate func text(in context: GoalContext) -> String {
        guard context.chatID == sessionID else { return "" }
        return text
    }
}

/// The goal prompt the composer displays, not a verification or send payload.
package enum GoalPanelContent {
    /// - Input: the visible goal, current scope, owned reply (if any) and UI language.
    /// - Output: the localized prompt shown in the expanded goal panel.
    /// - What: includes only the current chat's finished reply.
    /// - Dependencies: `GoalPromptBuilder`, `GoalPanelReply`.
    package static func prompt(
        for goal: UserGoal, context: GoalContext, reply: GoalPanelReply?, language: AppLanguage
    ) -> String {
        GoalPromptBuilder.fullPrompt(goal: goal, lastAssistantText: reply?.text(in: context) ?? "", language: language)
    }
}
