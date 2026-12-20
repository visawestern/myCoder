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
    /// Значение поля `state` для хода, который закончился (стоп, ошибка,
    /// обрыв лимитом) посреди вызова: вызов без результата или недописанный
    /// ```tool блок; у такого вызова то же `state`.
    package static let interruptedState = "interrupted"
    /// Значение поля `state` у вызова инструмента идущего хода, который ещё
    /// не вернул результат (нативный или уже разобранный текстовый вызов).
    package static let runningCallState = "running"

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
    /// - Output: `"streaming"`, `"interrupted"` или `"finished"`.
    /// - What: однозначная метка состояния для экспорта: идущий ход —
    ///   streaming; законченный ход, оборванный посреди вызова (вызов без
    ///   результата или недописанный ```tool блок в тексте), — interrupted;
    ///   иначе finished.
    /// - Dependencies: `isInProgress`, `isUnfinishedCall`, `hasOpenToolFence`.
    package static func state(of message: Message) -> String {
        if isInProgress(message) { return streamingState }
        guard message.role == .assistant else { return finishedState }
        let interrupted = hasOpenToolFence(message)
            || message.parts.contains { isUnfinishedCall($0, in: message) }
        return interrupted ? interruptedState : finishedState
    }

    /// - Input: сообщение чата.
    /// - Output: true — в `content` или в последней текстовой части остался
    ///   незакрытый ```tool блок.
    /// - What: признак вызова, который начали писать и не дописали.
    /// - Dependencies: `splitPartialToolCall`.
    package static func hasOpenToolFence(_ message: Message) -> Bool {
        if splitPartialToolCall(message.content).partial != nil { return true }
        guard let text = lastTextPart(message.parts) else { return false }
        return splitPartialToolCall(text).partial != nil
    }

    /// - Input: части сообщения.
    /// - Output: текст последней текстовой части или nil.
    /// - What: чтение без изменений.
    /// - Dependencies: `MessagePartContent`.
    private static func lastTextPart(_ parts: [MessagePartContent]) -> String? {
        for part in parts.reversed() {
            if case .text(let value) = part { return value }
        }
        return nil
    }

    /// - Input: часть сообщения и само сообщение.
    /// - Output: true — это вызов инструмента с callID, у которого нет
    ///   результата ни в памяти, ни в хранилище.
    /// - What: вызов, записанный при старте (`result == nil`) и не получивший
    ///   результата. Вызов из истории с метаданными `toolResultMeta` уже
    ///   сохранён целиком (его результат мог быть пустым) и незаконченным не
    ///   считается; вызов без callID не сопоставить с результатом — тоже.
    /// - Dependencies: `MessagePartContent`, `Message.toolResultMeta`.
    package static func isUnfinishedCall(_ part: MessagePartContent, in message: Message) -> Bool {
        guard case .toolCall(_, _, let result, let callID) = part, result == nil,
              let callID, !callID.isEmpty else { return false }
        return message.toolResultMeta[callID] == nil
    }

    /// - Input: часть сообщения и само сообщение.
    /// - Output: `"running"` у вызова без результата в идущем ходе,
    ///   `"interrupted"` — в законченном; nil у остальных частей.
    /// - What: метка конкретного незавершённого вызова для экспорта.
    /// - Dependencies: `isUnfinishedCall`, `isInProgress`.
    package static func callState(of part: MessagePartContent, in message: Message) -> String? {
        guard message.role == .assistant, isUnfinishedCall(part, in: message) else { return nil }
        return isInProgress(message) ? runningCallState : interruptedState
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
    /// - What: у идущего или оборванного хода выносит незакрытый блок из
    ///   `content` и из последней текстовой части (пустая после выноса часть
    ///   убирается).
    /// - Dependencies: `state(of:)`, `splitPartialToolCall`.
    package static func split(_ message: Message) -> Split {
        guard state(of: message) != finishedState else {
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
