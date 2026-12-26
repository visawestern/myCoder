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
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let body = strippingFences(trimmed),
              body.hasPrefix("{"), body.hasSuffix("}") else { return nil }
        guard let verdict = GoalVerdictParser.parse(body), verdict.valid else { return nil }
        return Presentation(complete: verdict.complete,
                            notDone: verdict.notDone,
                            reason: verdict.reason)
    }

    /// - Input: the complete message, trimmed only at its outer boundary.
    /// - Output: plain JSON or the body of a complete standalone JSON fence.
    /// - What: never discard surrounding prose or turn an unclosed example
    ///   into a reported verdict. Keep the contained JSON bytes intact.
    /// - Dependencies: exact newline boundaries and UTF-8.
    private static func strippingFences(_ text: String) -> String? {
        guard text.hasPrefix("```") else { return text }
        let bytes = text.utf8
        guard let first = bytes.firstIndex(of: 0x0A), let last = bytes.lastIndex(of: 0x0A),
              first < last else { return nil }
        let opening = String(decoding: bytes[..<first], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let language = String(opening.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        let closing = String(decoding: bytes[bytes.index(after: last)...], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard language.isEmpty || language.lowercased() == "json", closing == "```" else { return nil }
        // Only the two complete outer fence lines are removed. Backticks
        // inside a JSON string and CRLF/non-ASCII payload bytes are untouched.
        return String(decoding: bytes[bytes.index(after: first)..<last], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
