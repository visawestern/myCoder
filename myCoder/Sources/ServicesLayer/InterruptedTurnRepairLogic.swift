import Foundation

import MyCoderCore
import MyCoderStorage
/// Ремонт оборванных ходов при загрузке истории из БД.
///
/// Ассистентское сообщение, сохранённое как незавершённое (`isFinished == false`)
/// и не стримящееся в памяти, — это ход, посреди которого приложение умерло
/// или было перезапущено. Без ремонта такой ход вечно выглядит живым:
/// «Waiting for … to respond…», спойлер thinking «идёт», а стриминговая
/// индикация может гореть на мёртвом чате. Ремонт закрывает ход и, если в нём
/// осталась только служебная статусная строка, заменяет её честной пометкой.
/// Живые стримящиеся ходы и уже завершённые сообщения не трогаются.
package enum InterruptedTurnRepairLogic {
    /// Текст, который видит пользователь вместо вечного «Waiting for …».
    package static let interruptedNote = "⚠️ Turn interrupted — the app stopped before the provider finished answering."

    /// Мёртвый ход: ассистент, не завершён и не стримится.
    ///
    /// - Input: `message`.
    /// - Output: `true`, если сообщение было сохранено посреди хода и в этом
    ///   процессе никто его не стримит.
    /// - What: отличает прерванный ход от живого стрима и завершённой истории.
    /// - Dependencies: нет (чистая функция).
    package static func isDeadTurn(_ message: Message) -> Bool {
        message.role == .assistant && !message.isFinished && !message.isStreaming
    }

    /// Отремонтировать один мёртвый ход; остальные вернуть как есть.
    ///
    /// - Input: `message`.
    /// - Output: закрытая копия для мёртвого хода, исходное сообщение — для прочих.
    /// - What: закрывает ход; подлинный текст сохраняет, служебную строку заменяет.
    /// - Dependencies: `isStatusOnly`, `answerText`.
    package static func repaired(_ message: Message) -> Message {
        guard isDeadTurn(message) else { return message }

        var repaired = message
        repaired.finishInterrupted()

        let trimmedContent = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if isStatusOnly(trimmedContent) {
            let answer = answerText(in: message.parts)
            if !answer.isEmpty {
                // Старый статус мог сохраниться в content, хотя видимые
                // части уже содержат ответ. Восстанавливаем только его
                // текстовую проекцию, не трогая части и их порядок.
                repaired.content = answer
                return repaired
            }
            guard !hasNonTextVisibleParts(message.parts) else { return repaired }
        } else {
            guard trimmedContent.isEmpty && message.parts.isEmpty else { return repaired }
        }

        repaired.content = interruptedNote
        var parts: [MessagePartContent] = []
        var insertedNote = false
        for part in message.parts {
            if case .text(let text) = part, isStatusOnly(text) {
                if !insertedNote {
                    parts.append(.text(interruptedNote))
                    insertedNote = true
                }
                continue
            }
            parts.append(part)
        }
        if !insertedNote {
            parts.insert(.text(interruptedNote), at: 0)
        }
        repaired.parts = parts
        return repaired
    }

    /// - Input: original lite assistant message and its in-memory repair.
    /// - Output: conditional persistence plan for that exact unfinished row, never a full save.
    /// - What: captures only the state/body and the exact status text offsets already transformed by repair.
    /// - Dependencies: `isDeadTurn`, `isStatusOnly`, `InterruptedTurnStorageRepair`.
    package static func storageRepair(
        from original: Message, to repaired: Message
    ) -> InterruptedTurnStorageRepair? {
        guard isDeadTurn(original), repaired.isFinished, repaired.wasInterrupted,
              repaired.id == original.id else { return nil }

        let textChanged = !original.parts.elementsEqual(repaired.parts) { before, after in
            switch (before, after) {
            case let (.text(a), .text(b)): return a.utf8.elementsEqual(b.utf8)
            case (.text, _), (_, .text): return false
            default: return true // repair never changes nontext parts
            }
        }
        let textEdit: InterruptedTurnStorageRepair.TextEdit
        if textChanged, repaired.content == interruptedNote {
            let offsets = original.parts.indices.filter { index in
                if case .text(let text) = original.parts[index] { return isStatusOnly(text) }
                return false
            }
            textEdit = offsets.isEmpty
                ? .insertNoteAtFront(interruptedNote)
                : .replaceStatuses(offsets: offsets, note: interruptedNote)
        } else {
            textEdit = .unchanged
        }
        return InterruptedTurnStorageRepair(original: original, content: repaired.content, textEdit: textEdit)
    }

    /// Отремонтировать список сообщений (порядок и состав не меняются).
    ///
    /// - Input: `messages` — загруженная из БД история.
    /// - Output: тот же список с отремонтированными мёртвыми ходами.
    /// - What: применяет `repaired(_:)` к каждой строке за один проход.
    /// - Dependencies: `repaired(_:)`.
    package static func repaired(_ messages: [Message]) -> [Message] {
        messages.map(repaired(_:))
    }

    /// id сообщений, которые ремонт изменит (для записи ремонта обратно в БД).
    ///
    /// - Input: `messages` — исходный (не отремонтированный) список.
    /// - Output: id мёртвых ходов в порядке списка.
    /// - What: вызывающий стор сохраняет именно эти строки обратно в БД.
    /// - Dependencies: нет (чистая функция).
    package static func changedIDs(in messages: [Message]) -> [String] {
        messages.filter(isDeadTurn(_:)).map(\.id)
    }

    /// - Input: содержимое сообщения или его текстовой части.
    /// - Output: true только для целой служебной строки.
    /// - What: не удаляет ответ с упоминанием статуса или несколькими строками.
    /// - Dependencies: формы `SendStatusText` и локальных сообщений web-чата.
    package static func isStatusOnly(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.contains(where: \.isNewline) else { return false }
        if let label = statusPayload(in: line, prefix: "Waiting for ", suffix: " to respond…") {
            return !label.trimmingCharacters(in: .whitespaces).isEmpty
        }
        if let model = statusPayload(in: line, prefix: "Thinking… (", suffix: ")") {
            // thinkingPlaceholder допускает пустой ID и скобки в имени.
            // Закрытие внешней скобки до конца строки означает иной текст.
            var depth = 0
            for character in model {
                if character == "(" { depth += 1 }
                if character == ")" {
                    guard depth > 0 else { return false }
                    depth -= 1
                }
            }
            return depth == 0
        }
        if let method = statusPayload(in: line, prefix: "Sent via ", suffix: ", waiting for response…") {
            return !method.trimmingCharacters(in: .whitespaces).isEmpty
        }
        switch line {
        case "⏳ Running tools...", "Refreshing model catalog before retry…",
             "Chat input not found — page may need manual login.":
            return true
        default:
            return false
        }
    }

    /// - Input: одна строка и точные границы локального шаблона.
    /// - Output: значение между границами, либо nil для другой строки.
    /// - What: сверяет и начало, и конец без поиска фрагмента внутри ответа.
    /// - Dependencies: String.
    private static func statusPayload(in line: String, prefix: String, suffix: String) -> Substring? {
        guard line.hasPrefix(prefix), line.hasSuffix(suffix),
              line.count >= prefix.count + suffix.count else { return nil }
        return line.dropFirst(prefix.count).dropLast(suffix.count)
    }

    /// - Input: сохранённые части сообщения.
    /// - Output: видимый текст без пустых и чисто служебных частей.
    /// - What: использует тот же критерий, что и для content, и сохраняет
    ///   исходный текст и порядок частей.
    /// - Dependencies: `isStatusOnly`.
    private static func answerText(in parts: [MessagePartContent]) -> String {
        parts.compactMap { part -> String? in
            guard case .text(let text) = part,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !isStatusOnly(text) else { return nil }
            return text
        }.joined(separator: "\n\n")
    }

    /// - Input: сохранённые части сообщения.
    /// - Output: есть ли видимая содержательная часть помимо текста.
    /// - What: сохраняет прежнее поведение для инструментов и вложений.
    /// - Dependencies: MessagePartContent.
    private static func hasNonTextVisibleParts(_ parts: [MessagePartContent]) -> Bool {
        parts.contains { part in
            switch part {
            case .toolCall, .image, .compiledContext, .orchestratorNote:
                return true
            case .text, .reasoning, .stepStart, .stepFinish, .routeInfo, .contextAssembly:
                return false
            }
        }
    }
}
