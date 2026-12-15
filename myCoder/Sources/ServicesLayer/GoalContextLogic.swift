import Foundation

import MyCoderCore
import MyCoderStorage
/// Where a goal belongs: to one chat and/or to one project.
///
/// Before binding (user directive 2026-11-08) a goal was global: every chat's
/// sidebar and composer showed the same newest goal, so a goal "migrated"
/// between chats. A goal now carries `chatID`/`projectPath` and is visible
/// only in its own scope:
///
/// - chat-bound goal (`chatID != nil`) — only that chat;
/// - project goal (`chatID == nil`, `projectPath != nil`) — only the
///   project-level view (no open chat), never inside a chat;
/// - legacy goal (both nil) — only outside any chat/project, so existing
///   goals stay reachable instead of silently disappearing.
///
/// Directive 2026-11-13 tightened project goals: opening another chat must
/// never surface a goal that belongs to a different conversation. A goal is
/// bound to the chat on launch, which is the only transition from project
/// scope into a conversation.
package struct GoalContext: Equatable, Sendable {
    package var chatID: String?
    package var projectPath: String?

    package init(chatID: String? = nil, projectPath: String? = nil) {
        self.chatID = chatID
        self.projectPath = projectPath
    }

    package var hasChat: Bool { !(chatID ?? "").isEmpty }
    package var hasProject: Bool { !(projectPath ?? "").isEmpty }
}

package enum GoalContextLogic {

    /// Whether the goal belongs to this chat/project.
    ///
    /// A chat context is strict: only a goal bound to THIS chat matches.
    /// Project-wide and legacy unbound goals never appear inside a chat, so
    /// switching chats can never move a goal into another conversation
    /// (user directive 2026-11-13). Outside a chat (project-level view) a
    /// project goal stays reachable, and a fully unbound legacy goal is shown
    /// only when there is no context at all.
    package static func matches(_ goal: UserGoal, context: GoalContext) -> Bool {
        let chatID = normalized(context.chatID)
        let projectPath = normalized(context.projectPath)

        if let chatID {
            return normalized(goal.chatID) == chatID
        }
        if let projectPath {
            return normalized(goal.chatID) == nil
                && normalized(goal.projectPath) == projectPath
        }
        return normalized(goal.chatID) == nil && normalized(goal.projectPath) == nil
    }

    package static func visibleGoals(_ goals: [UserGoal], context: GoalContext) -> [UserGoal] {
        goals.filter { matches($0, context: context) }
    }

    /// The goal a command (/goal start/pause/…) acts on in this context.
    /// Falls back to `nil` when the context has a chat/project and no goal
    /// belongs to it — never silently picks another chat's goal.
    package static func target(in goals: [UserGoal], context: GoalContext) -> UserGoal? {
        let visible = visibleGoals(goals, context: context)
        return visible.first
    }

    /// Build the goal scope from the app state values: the session's project
    /// wins over the selected workspace; a standalone chat has no project and
    /// therefore cannot inherit project goals.
    package static func context(chatID: String?,
                        sessionDirectory: String?,
                        selectedWorkspacePath: String?) -> GoalContext {
        let chat = normalized(chatID)
        let directory = normalized(sessionDirectory)
        let project: String?
        if let directory, directory != ChatSession.standaloneProjectKey {
            project = directory
        } else if directory == ChatSession.standaloneProjectKey {
            project = nil
        } else {
            project = normalized(selectedWorkspacePath)
        }
        return GoalContext(chatID: chat, projectPath: project)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
