import Foundation

/// Правила авто-продолжения ответа, оборванного лимитом вывода провайдера
/// (книга улучшений, п. 1.1).
///
/// Если провайдер вернул `finish_reason: length` и в ответе нет попытки
/// вызова инструмента, хост сам просит модель продолжить с места обрыва и
/// склеивает части. Число продолжений на один ответ ограничено; после
/// исчерпания лимита ход не обрывается, а пользователь видит подсказку
/// поднять лимит.
package enum StreamContinuationLogic {
    /// Сколько продолжений подряд допускается на один ответ.
    package static let defaultMaxContinuations = 3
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
    /// - What: только обрыв лимитом без попытки вызова инструмента и при
    ///   непустом тексте; не больше `maxContinuations` продолжений.
    /// - Dependencies: `isCutByOutputLimit`, `looksLikeToolCallAttempt`.
    package static func shouldContinue(finishReason: String?,
                                       response: String,
                                       continuationCount: Int,
                                       maxContinuations: Int = defaultMaxContinuations) -> Bool {
        guard isCutByOutputLimit(finishReason: finishReason) else { return false }
        guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard continuationCount < maxContinuations else { return false }
        return !looksLikeToolCallAttempt(response)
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
