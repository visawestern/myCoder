import Foundation

import MyCoderCore
import MyCoderStorage
/// The concrete action the app should perform when a slash command is entered
/// (plan Раздел 5 Блок 1/Блок 3). Pure result type so execution is testable
/// without UI: the view layer maps each case to a real side effect.
package enum SlashCommandAction: Equatable {
    /// Set the session goal to `text` (persisted; shown in TopBar).
    case setSessionGoal(String)
    /// Show the current session goal (no argument given).
    case showSessionGoal
    /// Switch the session into planning mode (no mutations).
    case enterPlanMode
    /// Open the commit composer prefilled from the current diff.
    case openCommitComposer
    /// Create a pull request for the current branch.
    case createPullRequest
    /// Request a review of the last diff/change.
    case requestReview
    /// Inject a templated instruction into the outgoing message.
    case injectInstruction(String)
    /// Show contextual info (open files, branch, model/provider).
    case showContext
    case projectCommand(BuiltInSlashCommand, String)
    case summarizeConversation
    /// Replace the model-bound history with a factual summary (context shrink).
    case compactConversation
    /// Store a durable project fact from `/remember <text>`.
    case remember(String)
    /// Manage a ЦЕЛЬ goal (`/goal`): create/start/pause/resume/delete/list.
    case goal(GoalCommand)
    /// The command needs a git repo but none is present.
    case gitRequiredError(command: String)
    /// Unknown command; suggest available ones.
    case unknownCommand(name: String, available: [String])
    /// Not a command — send the text as-is.
    case passthrough(String)
}

/// Executes slash commands into `SlashCommandAction`s (plan Раздел 5 Блок 3 п.30-32).
package struct SlashCommandExecutor {
    package let hasGitRepo: Bool
    package let commands: [SlashCommand]
    package let homeDirectory: URL
    private let customIsEnabled: (String) -> Bool
    private let recordUsage: (String) -> Void

    package init(hasGitRepo: Bool,
         commands: [SlashCommand] = SlashCommandRegistry.builtInCommands,
         homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
         customIsEnabled: @escaping (String) -> Bool = { !CommandFileManager.isDisabled($0) },
         recordUsage: @escaping (String) -> Void = { SlashCommandRegistry.recordUsage(name: $0) }) {
        self.hasGitRepo = hasGitRepo
        self.commands = commands
        self.homeDirectory = homeDirectory
        self.customIsEnabled = customIsEnabled
        self.recordUsage = recordUsage
    }

    /// Interpret a raw input line. Returns `.passthrough` when it isn't a command.
    /// - Input: `input` — String
    /// - Output: SlashCommandAction
    /// - What: Interpret a raw input line. Returns `.passthrough` when it isn't a command.
    /// - Dependencies: `SlashCommandAction`, `SlashCommandRegistry.parse`, `SlashCommandRegistry.resolve`, injected usage recorder, `CommandFileManager.templateBody`, `GoalCommandLogic.parse`
    package func execute(_ input: String) -> SlashCommandAction {
        guard let parsed = SlashCommandRegistry.parse(input) else {
            return .passthrough(input)
        }
        guard let command = SlashCommandRegistry.resolve(parsed, in: commands) else {
            return .unknownCommand(name: parsed.name,
                                   available: commands.map { $0.name }.sorted())
        }
        guard case .builtIn(let builtIn) = command.kind else {
            // The registry is a snapshot. Explicit Send must still own an
            // enabled real template; a stale command must never send a raw marker.
            guard case .custom(let path) = command.kind,
                  CommandFileManager.isAvailable(name: command.name, path: path,
                      homeDirectory: homeDirectory, isEnabled: customIsEnabled),
                  let template = CommandFileManager.templateBody(named: command.name,
                      argument: parsed.literalArgument, homeDirectory: homeDirectory),
                  !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  CommandFileManager.isAvailable(name: command.name, path: path,
                      homeDirectory: homeDirectory, isEnabled: customIsEnabled) else {
                return .unknownCommand(name: parsed.name, available: commands.filter { $0.name != parsed.name }.map(\.name).sorted())
            }
            recordUsage(command.name)
            return .injectInstruction(template)
        }
        recordUsage(command.name)

        // Git-required commands fail cleanly without a repo (plan Блок 3 п.35).
        if builtIn.requiresGit && !hasGitRepo {
            return .gitRequiredError(command: builtIn.name)
        }

        switch builtIn {
        case .goal:
            let goalCommand = GoalCommandLogic.parse("/goal \(parsed.argument)")
            if goalCommand == .none, parsed.argument.isEmpty {
                return .showSessionGoal
            }
            return .goal(goalCommand)
        case .plan:
            return .enterPlanMode
        case .commit:
            return .openCommitComposer
        case .pr:
            return .createPullRequest
        case .review:
            return .requestReview
        case .context:
            return .showContext
        case .remember:
            return .remember(parsed.argument)
        case .test, .verify, .todo:
            return .projectCommand(builtIn, parsed.argument)
        case .summarize:
            return .summarizeConversation
        case .compact:
            return .compactConversation
        case .explain:
            return .injectInstruction("Read the specified file or attached code. Explain it line by line with concrete references, without making changes. Target: \(parsed.literalArgument)")
        case .fix:
            return .injectInstruction("Reproduce the bug, inspect the relevant code and recent errors, implement a minimal fix allowed by the current mode, run a regression check and report the result. Bug: \(parsed.literalArgument)")
        case .refactor:
            return .injectInstruction("Inspect callers and tests, refactor preserving behavior and public contracts, then verify the changes. Target: \(parsed.literalArgument)")
        case .document:
            return .injectInstruction("Read the implementation and update its documentation or comments with accurate usage and limitations. Target: \(parsed.literalArgument)")
        case .debug:
            return .injectInstruction("Reproduce the issue, trace its cause, test a hypothesis, then report evidence and the next corrective step. Issue: \(parsed.literalArgument)")
        }
    }
}

/// Session goal state, persisted per session (plan Раздел 5 Блок 1 п.7-8).
/// The DB column `session_goal` is written by the app layer; this store is the
/// in-memory + serialization contract that keeps it testable.
package struct SessionGoal: Codable, Equatable {
    package var text: String
    package var setAt: Date

    package init(text: String, setAt: Date = Date()) {
        self.text = text
        self.setAt = setAt
    }
}

package enum SessionGoalLogic {
    /// Apply a `setSessionGoal` action, returning the new goal (or nil to clear).
    /// - Input: `action` — SlashCommandAction, `current` — SessionGoal?
    /// - Output: SessionGoal?
    /// - What: Apply a `setSessionGoal` action, returning the new goal (or nil to clear).
    /// - Dependencies: `SlashCommandAction`, `SessionGoal`
    package static func apply(action: SlashCommandAction, current: SessionGoal?) -> SessionGoal? {
        switch action {
        case .setSessionGoal(let text):
            return text.isEmpty ? nil : SessionGoal(text: text)
        default:
            return current
        }
    }

    /// TopBar badge label for a goal (truncated) (plan Блок 1 п.9).
    /// - Input: `goal` — SessionGoal?, `maxLength` — Int
    /// - Output: String?
    /// - What: TopBar badge label for a goal (truncated) (plan Блок 1 п.9).
    /// - Dependencies: `SessionGoal`
    package static func badgeLabel(for goal: SessionGoal?, maxLength: Int = 40) -> String? {
        guard let goal = goal, !goal.text.isEmpty else { return nil }
        if goal.text.count <= maxLength { return "🎯 \(goal.text)" }
        let idx = goal.text.index(goal.text.startIndex, offsetBy: maxLength)
        return "🎯 \(goal.text[..<idx])…"
    }
}
