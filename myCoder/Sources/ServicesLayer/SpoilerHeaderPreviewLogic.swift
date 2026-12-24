import Foundation

import MyCoderCore
import MyCoderStorage
/// Превью первой строки содержимого спойлера для его закрытой шапки
/// (owner report 2026-12-06).
///
/// - Input: текст содержимого спойлера, уже загруженный в память.
/// - Output: одна строка превью или nil, если содержательного текста нет.
/// - What: берёт первую непустую строку, схлопывает пробелы; ничего не
///   загружает — источник обязан быть в памяти (ленивая загрузка закрытого
///   спойлера не запускается ради превью).
/// - Dependencies: нет (чистая функция).
package enum SpoilerHeaderPreviewLogic {

    /// - Input: `text` — содержимое спойлера.
    /// - Output: первая непустая строка с одним пробелом между словами
    ///   или nil для пустого текста.
    /// - What: пропускает пустые строки, обрезает края, схлопывает
    ///   пробельные последовательности.
    /// - Dependencies: нет.
    package static func firstLine(of text: String) -> String? {
        // Scan only to the next LF Character, rather than splitting the
        // entire (potentially very long) hidden body into an array.
        // Use Character boundaries just like the previous split(separator:);
        // in particular, the existing CRLF-grapheme semantics stay unchanged.
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(of: "\n") ?? text.endIndex
            let collapsed = text[start..<end]
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            if !collapsed.isEmpty { return collapsed }
            guard end < text.endIndex else { break }
            start = text.index(after: end)
        }
        return nil
    }

    /// - Input: the current disclosure state and its already-loaded code.
    /// - Output: the same closed-header preview, or an empty open header suffix.
    /// - What: an open header never computes a hidden preview.
    /// - Dependencies: firstLine(of:), headerSuffix(isExpanded:preview:).
    package static func headerSuffix(isExpanded: Bool, text: String) -> String {
        guard !isExpanded else { return "" }
        return headerSuffix(isExpanded: false, preview: firstLine(of: text))
    }

    /// - Input: `isExpanded` — раскрыт ли спойлер; `preview` — результат `firstLine(of:)`.
    /// - Output: суффикс шапки ` — превью` только для закрытого спойлера
    ///   с непустым превью; иначе пустая строка.
    /// - What: открытый спойлер показывает шапку без превью, закрытый —
    ///   с тире и первой строкой; висячего тире без превью не допускает.
    /// - Dependencies: нет.
    package static func headerSuffix(isExpanded: Bool, preview: String?) -> String {
        guard !isExpanded, let preview,
              !preview.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        return " — \(preview)"
    }
}
