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
    /// - What: закрывает ход; служебную статус-строку заменяет честной пометкой.
    /// - Dependencies: `SendWaitAnswerLogic` (маркеры служебных строк).
    package static func repaired(_ message: Message) -> Message {
        guard isDeadTurn(message) else { return message }

        var repaired = message
        repaired.isFinished = true

        let trimmedContent = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let statusOnlyContent = !trimmedContent.isEmpty
            && isStatusOnly(message.content)
            && !hasRealVisibleParts(message)
        let completelyEmpty = trimmedContent.isEmpty && message.parts.isEmpty

        guard statusOnlyContent || completelyEmpty else { return repaired }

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

    /// Служебная строка, а не ответ провайдера: «Waiting for …», «Thinking… (…)»,
    /// «⏳ Running tools…» и т.п. (тот же набор маркеров, что отличает живой
    /// статус от настоящего ответа в `SendWaitAnswerLogic`).
    ///
    /// - Input: `text` — проверяемая строка.
    /// - Output: `true`, если строка целиком служебная.
    /// - What: ищет маркеры статусов в обрезанной строке.
    /// - Dependencies: `SendWaitAnswerLogic.statusMarkers`.
    package static func isStatusOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return SendWaitAnswerLogic.statusMarkers.contains { trimmed.contains($0) }
    }

    /// Есть ли в сообщении видимая часть, кроме служебных статус-строк:
    /// реальный текст, вызов инструмента, картинка или пакет контекста.
    ///
    /// - Input: `message`.
    /// - Output: `true`, если видимая реальная часть есть.
    /// - What: перебирает части и отличает реальный текст от статус-строк.
    /// - Dependencies: `SendWaitAnswerLogic.isRealAnswer`.
    private static func hasRealVisibleParts(_ message: Message) -> Bool {
        for part in message.parts {
            switch part {
            case .text(let text):
                if SendWaitAnswerLogic.isRealAnswer(text) { return true }
            case .toolCall, .image, .compiledContext, .orchestratorNote:
                return true
            case .reasoning, .stepStart, .stepFinish, .routeInfo, .contextAssembly:
                continue
            }
        }
        return false
    }
}
