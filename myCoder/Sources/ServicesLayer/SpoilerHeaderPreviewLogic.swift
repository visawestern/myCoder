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
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let collapsed = rawLine
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            if !collapsed.isEmpty { return collapsed }
        }
        return nil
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
