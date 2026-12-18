import Foundation

import MyCoderCore
import MyCoderStorage
package enum PlanQuestionWizardLogic {
    /// - Input: вопрос, выбранные варианты, тексты «другое».
    /// - Output: true, если вопрос отвечен.
    /// - What: учитывает выборы и текст other.
    /// - Dependencies: `PlanQuestion`.
    package static func isQuestionAnswered(
        _ question: PlanQuestion,
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> Bool {
        let selected = selections[question.id] ?? []
        let other = otherTexts[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !selected.isEmpty || !other.isEmpty
    }

    /// - Input: шаг, вопросы, выборы, тексты.
    /// - Output: true, если можно идти дальше.
    /// - What: проверяет, что вопрос шага отвечен.
    /// - Dependencies: `isQuestionAnswered`.
    package static func canAdvance(
        step: Int,
        questions: [PlanQuestion],
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> Bool {
        guard questions.indices.contains(step) else { return false }
        return isQuestionAnswered(questions[step], selections: selections, otherTexts: otherTexts)
    }

    /// - Input: вопросы, выборы, тексты.
    /// - Output: true, если отвечены все.
    /// - What: allSatisfy по isQuestionAnswered.
    /// - Dependencies: `isQuestionAnswered`.
    package static func allAnswered(
        questions: [PlanQuestion],
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> Bool {
        questions.allSatisfy { isQuestionAnswered($0, selections: selections, otherTexts: otherTexts) }
    }

    /// - Input: шаг и всего.
    /// - Output: true, если шаг последний (или вопросов нет).
    /// - What: сравнение step >= total-1.
    /// - Dependencies: нет.
    package static func isLastStep(step: Int, total: Int) -> Bool {
        guard total > 0 else { return true }
        return step >= total - 1
    }

    /// - Input: шаг и всего.
    /// - Output: «N / M».
    /// - What: 1-based подпись с минимумом 1.
    /// - Dependencies: нет.
    package static func progressLabel(step: Int, total: Int) -> String {
        "\(step + 1) / \(max(total, 1))"
    }

    /// - Input: шаг и всего.
    /// - Output: доля 0...1; 1 при отсутствии вопросов.
    /// - What: (step+1)/total.
    /// - Dependencies: нет.
    package static func progressFraction(step: Int, total: Int) -> Double {
        guard total > 0 else { return 1 }
        return Double(step + 1) / Double(total)
    }

    /// - Input: шаг.
    /// - Output: предыдущий шаг или nil на первом.
    /// - What: step-1 с защитой.
    /// - Dependencies: нет.
    package static func previousStep(from step: Int) -> Int? {
        step > 0 ? step - 1 : nil
    }

    /// - Input: шаг и всего.
    /// - Output: следующий шаг или nil на последнем.
    /// - What: step+1 с защитой.
    /// - Dependencies: нет.
    package static func nextStep(from step: Int, total: Int) -> Int? {
        step < total - 1 ? step + 1 : nil
    }
}
