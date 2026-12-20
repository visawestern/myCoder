import Foundation

import MyCoderCore

/// Экспорт хода, который ещё генерируется (книга, п. 7.5).
///
/// Раньше JSON-экспорт посреди стрима выглядел повреждённым: `isFinished:
/// false` без пояснения и сырой недописанный ```tool блок прямо в `content`
/// ассистента. Здесь — чистая логика: явное состояние хода и вынос
/// незакрытого блока вызова в отдельное поле `partialToolCall`.
package enum ChatExportStreamingLogic {

    /// Значение поля `state` для хода, который ещё идёт.
    package static let streamingState = "streaming"
    /// Значение поля `state` для законченного хода.
    package static let finishedState = "finished"

    /// Сообщение после выноса незакрытого блока вызова.
    package struct Split {
        /// Текст без недописанного блока (хвостовые пробелы убраны).
        package let content: String
        /// Части сообщения: в последней текстовой части блок тоже вынесен.
        package let parts: [MessagePartContent]
        /// Сырой незакрытый блок от ```tool до конца или nil.
        package let partialToolCall: String?
    }

    /// - Input: сообщение чата.
    /// - Output: true — ход ассистента ещё генерируется или не завершён
    ///   (стрим идёт либо ход стоит на паузе с вопросом).
    /// - What: пользовательские и системные сообщения всегда законченные;
    ///   у ассистента законченность — `isFinished` без живого стрима.
    /// - Dependencies: `Message`.
    package static func isInProgress(_ message: Message) -> Bool {
        message.role == .assistant && (message.isStreaming || !message.isFinished)
    }

    /// - Input: a message in the export snapshot.
    /// - Output: a status bit for a live, uncut native call; never its preview.
    /// - What: paused and terminal messages do not report active native arguments.
    /// - Dependencies: Message, StreamingToolCard.origin.
    package static func hasIncompleteNativeToolCall(_ message: Message) -> Bool {
        message.role == .assistant && message.isStreaming && !message.isFinished
            && message.toolProgress.cards.contains { $0.origin == .nativeToolCall && !$0.truncatedByLimit }
    }

    /// - Input: сообщение чата.
    /// - Output: `"streaming"` или `"finished"`.
    /// - What: однозначная метка состояния для экспорта.
    /// - Dependencies: `isInProgress`.
    package static func state(of message: Message) -> String {
        isInProgress(message) ? streamingState : finishedState
    }

    /// - Input: текст ответа (возможно, оборванный посреди вызова).
    /// - Output: текст до незакрытого ```tool блока и сам блок; без блока —
    ///   исходный текст и nil.
    /// - What: ищет последний открытый блок ровно ```tool (не ```tool_result
    ///   и не иной язык с тем же началом); закрытые блоки не трогает.
    /// - Dependencies: `StreamingToolCallCardLogic.lastOpenFence`.
    package static func splitPartialToolCall(_ text: String) -> (text: String, partial: String?) {
        guard let fence = StreamingToolCallCardLogic.lastOpenFence(in: text) else { return (text, nil) }
        let afterTag = text[fence...].dropFirst("```tool".count)
        if let next = afterTag.first, next.isLetter || next.isNumber || next == "_" || next == "-" {
            return (text, nil)
        }
        let before = String(text[..<fence])
        let trimmed = String(before.reversed().drop(while: { $0.isWhitespace }).reversed())
        return (trimmed, String(text[fence...]))
    }

    /// - Input: сообщение чата.
    /// - Output: содержимое, части и вынесенный блок; у законченного хода —
    ///   всё без изменений и `partialToolCall == nil`.
    /// - What: у идущего хода выносит незакрытый блок из `content` и из
    ///   последней текстовой части (пустая после выноса часть убирается).
    /// - Dependencies: `isInProgress`, `splitPartialToolCall`.
    package static func split(_ message: Message) -> Split {
        guard isInProgress(message) else {
            return Split(content: message.content, parts: message.parts, partialToolCall: nil)
        }
        let contentSplit = splitPartialToolCall(message.content)
        var parts = message.parts
        var partPartial: String?
        if let index = parts.lastIndex(where: { if case .text = $0 { return true } else { return false } }),
           case .text(let value) = parts[index] {
            let partSplit = splitPartialToolCall(value)
            if let partial = partSplit.partial {
                partPartial = partial
                if partSplit.text.isEmpty {
                    parts.remove(at: index)
                } else {
                    parts[index] = .text(partSplit.text)
                }
            }
        }
        return Split(content: contentSplit.text, parts: parts,
                     partialToolCall: contentSplit.partial ?? partPartial)
    }
}
