import Foundation

/// MiniMax stream-token stripping for `ToolProtocolStripping` — split out
/// to keep the main stripping file inside the 600-line budget.
extension ToolProtocolStripping {

    /// Служебные токены MiniMax-стримов (`]<]minimax[>[`, `</content>`,
    /// `</command>`) текут в текст и reasoning как видимый мусор — вырезаем.
    ///
    /// - Input: `text` — сырой текст ответа.
    /// - Output: текст без служебных разделителей MiniMax.
    /// - What: глобальная замена фрагментов `]<]minimax[>` с необязательным
    ///   хвостом `[` и закрывающим тегом content/command/tool_call.
    /// - Dependencies: нет (чистая функция).
    package static func stripMiniMaxTokens(_ text: String) -> String {
        guard text.contains("minimax") || text.contains("]<]")
            || text.contains("</content>") || text.contains("</command>") else { return text }
        var out = text
        // Полные токены с необязательными хвостами + голые закрывающие теги.
        let pattern = #"(?:\]<\]minimax(?:\[>?)?(?:\[)?(?:</(?:content|command|tool_call)>)?|</(?:content|command)>)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        // Усечённый токен на самой границе стрима (lookahead нет — только суффикс).
        let partialSuffixes = ["]<]minimax[>", "]<]minimax[", "]<]minimax", "]<]minima",
                               "]<]minim", "]<]mini", "]<]min", "]<]mi", "]<]m", "]<]"]
        for suffix in partialSuffixes where out.hasSuffix(suffix) {
            out = String(out.dropLast(suffix.count))
            break
        }
        return out
    }
}
