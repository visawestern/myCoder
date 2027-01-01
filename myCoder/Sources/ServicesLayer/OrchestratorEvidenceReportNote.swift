import Foundation
import MyCoderCore

/// Full received child report for the user's display, separate from bounded
/// operational task reason and verifier prompt. A note is currently loaded
/// eagerly by lite chat history, so use the same 1 MiB single-field safety
/// convention as the app's bounded stored text reads. This is a parent-inline
/// storage/UI budget, not a claimed provider token limit.
package enum OrchestratorEvidenceReportNote {
    package static let maximumInlineUTF8Bytes = 1_048_576

    /// - Input: original worker/verifier provenance, full received report and captured UI language.
    /// - Output: complete received report within the parent-inline byte budget, or a grapheme-safe prefix and exact omission notice.
    /// - What: no 16k operational-reason clipping of a display report; exceptional inline limits are visible before opening details.
    /// - Dependencies: OrchestratorNoteLogic, AppLocalization, Swift UTF-8 and Character boundaries.
    package static func make(source: String, text: String, language: AppLanguage) -> String {
        let total = text.utf8.count
        let report = total <= maximumInlineUTF8Bytes ? text : boundedPrefix(text)
        let shown = report.utf8.count
        var header = OrchestratorNoteLogic.externalEvidenceHeaderPrefix + source
        if total > shown {
            let format = AppLocalization.string(.locOrchestratorEvidenceIncomplete, language: language)
            let notice = String(format: format, String(shown), String(total), String(total - shown))
            header += "\n" + notice
        }
        return header + OrchestratorNoteLogic.detailsSeparator + report
    }

    /// - Input: already received report exceeding the inline budget.
    /// - Output: longest whole-Character prefix that fits in UTF-8 bytes.
    /// - What: never split a grapheme or emit invalid/replaced UTF-8; only exceptional oversized reports walk Character boundaries.
    /// - Dependencies: maximumInlineUTF8Bytes and Swift String indices.
    private static func boundedPrefix(_ text: String) -> String {
        var end = text.startIndex
        var used = 0
        while end < text.endIndex {
            let next = text.index(after: end)
            let bytes = text[end..<next].utf8.count
            guard bytes <= maximumInlineUTF8Bytes - used else { break }
            used += bytes
            end = next
            if used == maximumInlineUTF8Bytes { break }
        }
        return String(text[..<end])
    }
}
