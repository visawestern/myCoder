import Foundation

import MyCoderCore
import MyCoderStorage
package enum PlanQuestionWizardLogic {
    package static func isQuestionAnswered(
        _ question: PlanQuestion,
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> Bool {
        let selected = selections[question.id] ?? []
        let other = otherTexts[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !selected.isEmpty || !other.isEmpty
    }

    package static func canAdvance(
        step: Int,
        questions: [PlanQuestion],
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> Bool {
        guard questions.indices.contains(step) else { return false }
        return isQuestionAnswered(questions[step], selections: selections, otherTexts: otherTexts)
    }

    package static func allAnswered(
        questions: [PlanQuestion],
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> Bool {
        questions.allSatisfy { isQuestionAnswered($0, selections: selections, otherTexts: otherTexts) }
    }

    package static func isLastStep(step: Int, total: Int) -> Bool {
        guard total > 0 else { return true }
        return step >= total - 1
    }

    package static func progressLabel(step: Int, total: Int) -> String {
        "\(step + 1) / \(max(total, 1))"
    }

    package static func progressFraction(step: Int, total: Int) -> Double {
        guard total > 0 else { return 1 }
        return Double(step + 1) / Double(total)
    }

    package static func previousStep(from step: Int) -> Int? {
        step > 0 ? step - 1 : nil
    }

    package static func nextStep(from step: Int, total: Int) -> Int? {
        step < total - 1 ? step + 1 : nil
    }
}
