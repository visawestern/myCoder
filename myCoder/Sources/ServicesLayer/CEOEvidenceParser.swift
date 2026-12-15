import Foundation

import MyCoderCore
import MyCoderStorage
/// Извлекает бинарные доказательства из ответа агента. Ничего не додумывает:
/// если ответ не содержит явного PASS/FAIL — criterion считается неподтверждённой.
package enum CEOEvidenceParser {
    /// Разбирает ответ модуля.
    ///
    /// - Input: текст ответа и модуль с его AC и TEST ID.
    /// - Output: `CEOEvidence` с вердиктом теста и отмеченными критериями.
    /// - What: ищет `TEST_<id>: PASS/FAIL`, `PASS: <AC>`, `Reference`, `deviation`.
    /// - Dependencies:Foundation, `CEOModel`.
    package static func parse(answer: String, for module: CEOModule) -> CEOEvidence {
        let lowered = answer.lowercased()
        let testName = module.standaloneTest.isEmpty ? "test_\(module.id.lowercased())" : module.standaloneTest.lowercased()
        var testResult = "UNKNOWN"
        for line in answer.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces).lowercased()
            guard text.contains(testName) else { continue }
            // Вердикт у строки читаем у самой строки (F-GSM-3): формат
            // `TEST_<id>: PASS/FAIL ...` — первое слово после имени теста.
            // Иначе «FAIL (did not pass)» читалось как PASS, потому что
            // contains("pass") проверялся раньше contains("fail").
            var verdictText = text
            if let nameRange = text.range(of: testName) {
                verdictText = String(text[nameRange.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " :-\t"))
            }
            if verdictText.hasPrefix("fail") {
                testResult = "FAIL"
            } else if verdictText.hasPrefix("pass") {
                testResult = "PASS"
            } else if text.contains("fail")
                || text.contains("did not pass") || text.contains("didn't pass")
                || text.contains("not pass") {
                testResult = "FAIL"
            } else if text.contains("pass") {
                testResult = "PASS"
            }
        }
        var criteria: [String: Bool] = [:]
        for line in answer.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.lowercased().hasPrefix("pass:") else { continue }
            let value = String(text.dropFirst("pass:".count)).trimmingCharacters(in: .whitespaces)
            if module.acceptanceCriteria.contains(value) { criteria[value] = true }
        }
        let hasReferenceComparison = lowered.contains("reference") && lowered.contains("deviation")
        let deviations = answer.split(separator: "\n").compactMap { line -> String? in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.lowercased().hasPrefix("- deviation:") else { return nil }
            let value = String(text.dropFirst("- deviation:".count)).trimmingCharacters(in: .whitespaces)
            return value == "none" || value.isEmpty ? nil : value
        }
        return CEOEvidence(testResult: testResult, criteria: criteria,
                           hasReferenceComparison: hasReferenceComparison,
                           deviations: deviations)
    }
}
