import Foundation

import MyCoderCore
import MyCoderStorage
/// Распознаёт сообщение, которое целиком является вердиктом проверки цели
/// (`{"complete":…,"notDone":[…],"reason":…}`), чтобы показать его чипом и
/// спойлером, а не сырым JSON (жалоба владельца 2026-11-09).
package enum GoalVerdictPresentationLogic {

    package struct Presentation: Equatable, Sendable {
        package let complete: Bool
        package let notDone: [String]
        package let reason: String

        /// - Input: display language.
        /// - Output: the message's reported status, not a host-verified result.
        /// - What: this JSON alone supplies no reviewer identity or evidence.
        /// - Dependencies: AppLocalization.
        package func title(language: AppLanguage) -> String {
            AppLocalization.string(complete ? .locGoalVerdictReportedComplete
                                            : .locGoalVerdictReportedIncomplete, language: language)
        }

        /// - Input: display language.
        /// - Output: the same provenance limitation for either reported status.
        /// - What: neither a true nor a false model claim establishes independence.
        /// - Dependencies: AppLocalization.
        package func sourceNotice(language: AppLanguage) -> String {
            AppLocalization.string(.locGoalVerdictIndependenceUnestablished, language: language)
        }
    }

    /// Вердикт распознаётся только когда JSON — это ВСЁ сообщение
    /// (допускаются ```json-фенсы и пробелы). Иначе обычный ответ с
    /// упоминанием JSON не должен превращаться в чип.
    /// - Input: `text` — String
    /// - Output: Presentation?
    /// - What: Вердикт распознаётся только когда JSON — это ВСЁ сообщение (допускаются ```json-фенсы и пробелы). Иначе обычный ответ с упоминанием JSON не должен превращаться в чип.
    /// - Dependencies: `Presentation`, `GoalVerdictParser.parse`
    package static func presentation(in text: String) -> Presentation? {
        // A visible ASCII prefix cannot be removed by whitespace trimming.
        // Only '{' or a backtick fence can start an entire verdict. Unusual
        // Unicode and whitespace prefixes retain the original parsing path.
        if let first = text.utf8.first, (0x21...0x7E).contains(first),
           first != 0x7B, first != 0x60 { return nil }
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        trimmed = strippingFences(trimmed)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return nil }
        guard let verdict = GoalVerdictParser.parse(trimmed), verdict.valid else { return nil }
        return Presentation(complete: verdict.complete,
                            notDone: verdict.notDone,
                            reason: verdict.reason)
    }

    /// - Input: `text` — ответ модели.
    /// - Output: текст без внешних ```-ограждений.
    /// - What: срезает первую строку-ограждение и закрывающее ограждение.
    /// - Dependencies: нет.
    private static func strippingFences(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        var body = text
        if let firstNewline = body.firstIndex(of: "\n") {
            body = String(body[body.index(after: firstNewline)...])
        }
        if let closing = body.range(of: "```", options: .backwards) {
            body = String(body[..<closing.lowerBound])
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
