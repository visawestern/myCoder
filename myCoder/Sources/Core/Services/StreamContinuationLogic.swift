import Foundation

/// Правила авто-продолжения ответа, оборванного лимитом вывода провайдера
/// (книга улучшений, п. 1.1).
///
/// Продолжения формируют один ответ. Текстовый вызов инструмента разрешено
/// разбирать только после сборки всего ответа без обрыва лимитом.
package enum StreamContinuationLogic {
    /// Запас на 30 КиБ при небольшом лимите и многобайтных данных.
    /// Верхняя граница страхует от бесконечного роста контекста.
    package static let defaultMaxContinuations = 64
    /// Текст запроса продолжения (язык протокола — английский).
    package static let continuationPrompt = "Continue exactly where you stopped. Do not repeat text already written and do not add any preamble."

    private static let limitReasons: Set<String> = ["length", "max_tokens", "max_output_tokens"]

    /// - Input: `finish_reason` провайдера.
    /// - Output: true, если ответ оборван лимитом вывода.
    /// - What: понимает length/max_tokens/max_output_tokens без учёта регистра.
    /// - Dependencies: `limitReasons`.
    package static func isCutByOutputLimit(finishReason: String?) -> Bool {
        guard let reason = finishReason?.lowercased(), !reason.isEmpty else { return false }
        return limitReasons.contains(reason)
    }

    /// - Input: причина финиша, текущий текст, число уже сделанных продолжений.
    /// - Output: true — нужно запросить продолжение.
    /// - What: продолжаем обычный текст и открытый блок tool. Закрытый
    ///   блок с обрывом и другие протоколы требуют повторного вызова.
    /// - Dependencies: `isCutByOutputLimit`, `hasOpenToolBlock`.
    package static func shouldContinue(finishReason: String?,
                                       response: String,
                                       continuationCount: Int,
                                       maxContinuations: Int = defaultMaxContinuations) -> Bool {
        guard isCutByOutputLimit(finishReason: finishReason) else { return false }
        guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard continuationCount < maxContinuations else { return false }
        return hasOpenToolBlock(response) || !looksLikeToolCallAttempt(response)
    }

    /// - Input: накопленный текст ответа.
    /// - Output: открыт ли последний блок вызова.
    /// - What: различает оборванный JSON и законченный вызов перед обрывом.
    /// - Dependencies: Foundation.
    package static func hasOpenToolBlock(_ text: String) -> Bool {
        guard let start = text.range(of: "```tool", options: [.backwards, .caseInsensitive]) else {
            return false
        }
        let tail = text[start.upperBound...]
        return !tail.contains("\n```")
    }

    private static let toolCallMarkers = [
        "```tool", "<tool_call", "<ernie:tool_call", "<function_calls",
        "<function_call", "<tool_use", "<invoke", "dsml| invoke",
        "dsml｜ invoke", "dsml invoke", "[tool call:", "<tool_name>", "⟨tool_name⟩"
    ]

    /// - Input: текст ответа модели.
    /// - Output: true, если текст похож на начало вызова инструмента.
    /// - What: ищет маркеры ```tool, <tool_call и подобные форматы.
    /// - Dependencies: `toolCallMarkers`.
    package static func looksLikeToolCallAttempt(_ text: String) -> Bool {
        let lower = text.lowercased()
        return toolCallMarkers.contains { lower.contains($0) }
    }

    /// - Input: уже склеенный текст и новая порция.
    /// - Output: текст без дубля на стыке.
    /// - What: если порция повторяет хвост уже написанного (до 500 символов),
    ///   повтор отбрасывается; иначе части просто соединяются.
    /// - Dependencies: нет.
    package static func stitch(existing: String, continuation: String) -> String {
        guard !existing.isEmpty else { return continuation }
        guard !continuation.isEmpty else { return existing }
        // Внутри аргумента файла совпадающие пробелы, кавычки и другие
        // байты на стыке могут быть частью данных. Сохраняем их дословно.
        if hasOpenToolBlock(existing) { return existing + continuation }
        let maxOverlap = min(500, existing.count, continuation.count)
        guard maxOverlap > 0 else { return existing + continuation }
        let existingChars = Array(existing)
        let continuationChars = Array(continuation)
        if maxOverlap >= 1 {
            for length in stride(from: maxOverlap, through: 1, by: -1) {
                if existingChars.suffix(length) == continuationChars.prefix(length) {
                    return existing + String(continuationChars.dropFirst(length))
                }
            }
        }
        return existing + continuation
    }

    /// - Input: исходные сообщения хода и уже полученная часть ответа.
    /// - Output: сообщения для запроса продолжения.
    /// - What: добавляет частичный ответ ассистента и просьбу продолжить.
    /// - Dependencies: `continuationPrompt`.
    package static func continuationMessages(_ messages: [DirectChatMessage],
                                             assistantPartial: String) -> [DirectChatMessage] {
        var next = messages
        next.append(DirectChatMessage(role: "assistant", content: assistantPartial))
        next.append(DirectChatMessage(role: "user", content: continuationPrompt))
        return next
    }

    /// - Input: номер продолжения и текущая длина склеенного текста.
    /// - Output: строка для чата и консоли о запрошенном продолжении.
    /// - What: называет номер продолжения и символ, с которого продолжено.
    /// - Dependencies: `L.t`.
    package static func noticeText(continuation: Int, characters: Int) -> String {
        L.t("Provider cut the answer at its output limit: continuing from character %@ (continuation %@)",
            String(characters), String(continuation))
    }
}
