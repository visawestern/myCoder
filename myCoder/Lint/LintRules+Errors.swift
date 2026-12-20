import Foundation

/// Правило против молча проглоченных ошибок (книга улучшений, п. 5.1).
///
/// `try?` превращает ошибку диска, базы, JSON или сети в nil без следа.
/// Осознанный `try?` стоит на строке с пояснением `// best-effort: <почему>`.
/// Правило — предупреждение (`warningRules`): baseline линтера держится пустым,
/// а рост общего числа `try?` останавливает `TryQuestionRatchetTests`.
extension LintRules {

    /// Пометка, которой поясняется осознанный `try?`.
    static let bestEffortMarker = "// best-effort:"

    /// - Input: путь и строки исходника.
    /// - Output: нарушение на каждый `try?` в коде без пояснения на той же строке.
    /// - What: `try?` в строках и комментариях не считается; пояснение
    ///   `// best-effort:` на строке снимает все её `try?`.
    /// - Dependencies: `sanitizedCode`, `bestEffortMarker`.
    static func unexplainedTryQuestion(path: String, lines: [String]) -> [LintViolation] {
        let code = sanitizedCode(lines: lines)
        var violations: [LintViolation] = []
        for (index, line) in code.enumerated() {
            let hits = line.components(separatedBy: "try?").count - 1
            guard hits > 0, !lines[index].contains(bestEffortMarker) else { continue }
            for _ in 0..<hits {
                violations.append(LintViolation(
                    rule: "try-question-unexplained", path: path, line: index + 1,
                    message: "try? without `// best-effort: <why>`; handle the error or log it (AppLog.attempt)"))
            }
        }
        return violations
    }
}
