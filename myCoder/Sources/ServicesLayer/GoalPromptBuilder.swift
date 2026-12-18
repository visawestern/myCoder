import Foundation

import MyCoderCore
import MyCoderStorage
/// Builds the FULL prompt of a goal — what the goal actually asks the main
/// model for: the goal itself, its plan once, the continuation instruction,
/// and the model's last answer when there is one.
///
/// The devil's-advocate verification prompt belongs to the internal review
/// call (`GoalVerificationService`), not to the main model: embedding it here
/// duplicated the goal and the whole plan and told the working model to
/// reply with a JSON verdict instead of doing the work (owner report
/// 2026-12-07).
///
/// The text is deterministic: the same goal always produces the same prompt,
/// so the panel and the sidebar show exactly what the model was told.
package enum GoalPromptBuilder {

    /// - Input: цель, последний ответ ассистента, язык.
    /// - Output: полный промпт проверки цели.
    /// - What: нумерует план с подзадачами и заметками и выбирает язык инструкций.
    /// - Dependencies: `UserGoal`, `AppLanguage`.
    package static func fullPrompt(goal: UserGoal, lastAssistantText: String = "", language: AppLanguage) -> String {
        let russian = language == .russian
        let planLines = goal.plan.enumerated().flatMap { index, item -> [String] in
            let note = item.note.map { " — \($0)" } ?? ""
            var lines = ["\(index + 1). [\(item.status.rawValue)] \(item.title)\(note)"]
            lines += item.subtasks.enumerated().map { subIndex, sub in
                let subNote = sub.note.map { " — \($0)" } ?? ""
                return "   \(index + 1).\(subIndex + 1). [\(sub.status.rawValue)] \(sub.title)\(subNote)"
            }
            return lines
        }.joined(separator: "\n")

        let goalLabel = russian ? "Цель" : "Goal"
        let planLabel = russian ? "План" : "Plan"
        let emptyPlan = russian ? "(план пуст)" : "(the plan is empty)"
        let continuationLabel = russian ? "Продолжение" : "Continuation"
        let lastAnswerLabel = russian ? "Последний ответ модели" : "Model's last answer"

        let continuation = goal.plan.isEmpty
            ? GoalVerificationPromptBuilder.readinessMessage(language: language)
            : GoalVerificationPromptBuilder.continuationMessage(language: language)

        var sections = [
            "\(goalLabel): \(goal.title)",
            "\(planLabel):\n\(planLines.isEmpty ? emptyPlan : planLines)",
            "\(continuationLabel):\n\(continuation)",
        ]
        // На старте ответа ещё нет: никакой фиктивной секции «(пусто)».
        if !lastAssistantText.isEmpty {
            sections.append("\(lastAnswerLabel):\n\(lastAssistantText)")
        }
        return sections.joined(separator: "\n\n")
    }
}

/// The prompt as the UI needs it: the text plus the rule that decides whether
/// it has to scroll.
///
/// A prompt longer than ten wrapped lines must not push the panel or the
/// composer away — it scrolls inside its own frame instead.
package struct GoalPromptPresentation: Equatable, Sendable {
    /// How many lines are shown before the prompt starts scrolling.
    package static let visibleLineLimit = 10

    package let text: String

    package init(text: String) {
        self.text = text
    }

    /// Number of lines in the prompt, counting explicit line breaks.
    package var lineCount: Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    /// True when the prompt is taller than the visible window.
    package var exceedsVisibleLines: Bool {
        lineCount > Self.visibleLineLimit
    }
}
