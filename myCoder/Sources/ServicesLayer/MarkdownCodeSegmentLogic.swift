import Foundation

import MyCoderCore
import MyCoderStorage
/// One visual piece of a markdown answer: prose rendered as a selectable text
/// surface, or a fenced code block rendered as its own code spoiler.
package enum MarkdownDisplaySegment: Equatable {
    case prose(String)
    case code(language: String, code: String)
}

/// Splits markdown into prose and fenced code blocks **in document order**.
///
/// The chat used to hand the whole message to one `NSTextView`, which can
/// only paint code as flat monospaced text. A code spoiler is a SwiftUI view,
/// so the message has to be split at fences first; everything outside fences
/// keeps the existing selectable renderer.
package enum MarkdownCodeSegmentLogic {
    /// - Input: `text` — markdown.
    /// - Output: сегменты прозы и код-блоков.
    /// - What: режет по fence-блокам, пустой текст даёт [].
    /// - Dependencies: `MarkdownDisplaySegment`, `flushProse`.
    package static func segments(from text: String) -> [MarkdownDisplaySegment] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lines = text.components(separatedBy: "\n")
        // The one-line prose path already has its final trimmed text.
        // Avoid a second buffer, join and trim without scanning multiline rows.
        if lines.count == 1, !lines[0].hasPrefix("```") {
            return [.prose(trimmed)]
        }

        return segmentsFromLines(lines)
    }

    /// - Input: original LF-separated lines, without any trimming before fence detection.
    /// - Output: ordered prose and code segments.
    /// - What: preserves the original multiline and fenced parser, including empty or unfinished fences.
    /// - Dependencies: MarkdownDisplaySegment, ToolProtocolStripping.
    private static func segmentsFromLines(_ lines: [String]) -> [MarkdownDisplaySegment] {
        var segments: [MarkdownDisplaySegment] = []
        var prose: [String] = []
        var index = 0

        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет накопленную прозу отдельным сегментом и очищает буфер.
        /// - Dependencies: `prose`, сегменты.
        func flushProse() {
            guard !prose.isEmpty else { return }
            let joined = prose.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            prose.removeAll()
            guard !joined.isEmpty else { return }
            segments.append(.prose(joined))
        }

        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("```") {
                flushProse()
                let language = String(line.dropFirst(3))
                    .trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                // A streaming answer can end mid-block, so an unclosed fence
                // is rendered as code too instead of leaking back to prose.
                while index < lines.count && !lines[index].hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                let codeText = code.joined(separator: "\n")
                // Хвост разорванного вызова в fence (`{"limit": 30}`) — не
                // код ответа, а утечка аргументов: спойлером не рисуем.
                guard !ToolProtocolStripping.isLoneArgObject(codeText) else {
                    continue
                }
                // Пустой (или только из пробелов/токенов) fence — не код:
                // пустой CODE-спойлер в чате не рисуем.
                guard !codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                segments.append(.code(language: language, code: codeText))
            } else {
                prose.append(line)
                index += 1
            }
        }

        flushProse()
        return segments
    }

    /// Prose pieces of one message, exactly as the chat hands them to the
    /// selectable markdown renderer. Prewarming these (and not the raw
    /// message with its fenced code blocks) is what makes a prewarmed entry
    /// actually hit when the row appears.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Prose pieces of one message, exactly as the chat hands them to the selectable markdown renderer. Prewarming these (and not the raw message with its fenced code blocks) is what makes a prewarmed entry actually hit when the row appears.
    /// - Dependencies: нет
    package static func proseTexts(from text: String) -> [String] {
        segments(from: text).compactMap { segment in
            guard case .prose(let prose) = segment else { return nil }
            return prose
        }
    }

    /// - Input: тексты сообщений.
    /// - Output: только prose-сегменты по каждому тексту.
    /// - What: разворачивает и конкатенирует результаты перегрузки.
    /// - Dependencies: `proseTexts(from:)`.
    package static func proseTexts(from texts: [String]) -> [String] {
        texts.flatMap { proseTexts(from: $0) }
    }
}
