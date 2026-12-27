import Foundation
import CoreFoundation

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
    /// - Dependencies: `Presentation`, exact JSON shape and typed scalar validation.
    package static func presentation(in text: String) -> Presentation? {
        // A visible ASCII prefix cannot be removed by whitespace trimming.
        // Only '{' or a backtick fence can start an entire verdict. Unusual
        // Unicode and whitespace prefixes retain the original parsing path.
        if let first = text.utf8.first, (0x21...0x7E).contains(first),
           first != 0x7B, first != 0x60 { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let body = strippingFences(trimmed),
              body.hasPrefix("{"), body.hasSuffix("}") else { return nil }
        return strictReportedVerdict(body)
    }

    /// - Input: the whole JSON body of the candidate card.
    /// - Output: its three explicitly recorded fields or nil.
    /// - What: preserve ordinary rendering when compacting would hide missing, malformed,
    ///   extra, ambiguous or contradictory facts. The active verifier's parser is not changed.
    /// - Dependencies: JSONSerialization, CFBoolean type identity and member count.
    private static func strictReportedVerdict(_ body: String) -> Presentation? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any], // best-effort: malformed JSON stays ordinary text.
              Set(object.keys) == ["complete", "notDone", "reason"],
              let complete = object["complete"] as? NSNumber, CFGetTypeID(complete) == CFBooleanGetTypeID(),
              let notDone = object["notDone"] as? [String], let reason = object["reason"] as? String,
              !(complete.boolValue && !notDone.isEmpty),
              hasUnambiguousThreeMembers(body) else { return nil }
        return Presentation(complete: complete.boolValue, notDone: notDone, reason: reason)
    }

    /// - Input: a JSONSerialization-validated object.
    /// - Output: true only for three top-level members and no trailing commas.
    /// - What: reject duplicate object keys before a dictionary can hide conflicting evidence,
    ///   and reject trailing commas even when Foundation accepts them. Structural bytes
    ///   inside quoted or escaped strings are not delimiters.
    /// - Dependencies: valid JSON nesting and UTF-8 structural bytes.
    private static func hasUnambiguousThreeMembers(_ body: String) -> Bool {
        var depth = 0, members = 0
        var quoted = false, escaped = false
        var previousStructuralByte: UInt8?
        for byte in body.utf8 {
            if quoted {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { quoted = false }
                continue
            }
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
            if (byte == 0x7D || byte == 0x5D), previousStructuralByte == 0x2C { return false }
            previousStructuralByte = byte
            switch byte {
            case 0x22: quoted = true
            case 0x7B, 0x5B: depth += 1
            case 0x7D, 0x5D: depth -= 1
            case 0x3A where depth == 1:
                members += 1
                if members > 3 { return false }
            default: break
            }
        }
        return members == 3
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
