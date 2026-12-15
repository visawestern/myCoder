import Foundation

import MyCoderCore
import MyCoderStorage
/// Асинхронная критика ответов в чатах: только реальные нарушения, без
/// подсказок и без выдуманных замечаний. Каждая record указывает на проблему.
package enum CEOCritiqueEngine {
    /// Возвращает список проблем; пустой список означает «критики нет».
    ///
    /// - Input: модуль, ответ агента, бинарные доказательства и опциональный референс.
    /// - Output: формулировки проблем без вариантов решений.
    /// - What: проверяет каждое AC, standalone test, сравнение с референсом,
    ///   отсутствие заглушек; не придумывает замечания сверх перечисленного.
    /// - Dependencies:`CEOModel`.
    package static func critique(module: CEOModule, answer: String,
                         evidence: CEOEvidence, reference: String?) -> [String] {
        var problems: [String] = []
        for criterion in module.acceptanceCriteria where evidence.criteria[criterion] != true {
            problems.append("AC \"\(criterion)\" has no PASS evidence in module \(module.id).")
        }
        if evidence.testResult.uppercased() != "PASS" {
            let test = module.standaloneTest.isEmpty ? "TEST_\(module.id)" : module.standaloneTest
            problems.append("Standalone test \(test) verdict is \(evidence.testResult), not PASS.")
        }
        if reference != nil && !evidence.hasReferenceComparison {
            problems.append("No comparison with the approved reference for \(module.id): deviation list is absent.")
        }
        let lowered = answer.lowercased()
        for marker in ["todo", "fixme", "заглушка", "not implemented"] where lowered.contains(marker) {
            problems.append("Placeholder text \"\(marker)\" found in the answer for \(module.id).")
        }
        return problems
    }

    /// Директива поиска профессиональных мануалов после трёх неудач.
    ///
    /// - Input: число задокументированных попыток исправления.
    /// - Output: текст директивы или nil.
    /// - What: останавливает угадывание и требует назвать именно недостающие факты.
    /// - Dependencies: нет.
    package static func manualDirective(attempts: Int) -> String? {
        guard attempts >= 3 else { return nil }
        return "Three documented fix attempts failed. Stop guessing: consult professional " +
               "manuals, record exact missing facts and report SOURCE_REQUIRED."
    }
}
