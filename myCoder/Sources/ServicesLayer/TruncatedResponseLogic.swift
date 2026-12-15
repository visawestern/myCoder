import Foundation

import MyCoderCore

/// Ответ, оборванный лимитом вывода провайдера (live 2026-12-15,
/// kitani/qwen4-35b: по умолчанию 1024 токена, `finish_reason: "length"`).
///
/// Хост раньше не читал `finish_reason` и исполнял оборванный блок
/// `write_file`: на диск ложились первые ~2.5 КБ файла, модель получала
/// «ok: wrote N chars» и бесконечно переписывала тот же файл заново.
/// Здесь — чистые решения: оборван ли ответ, нельзя ли исполнять его вызовы,
/// что сказать модели и пользователю.
package enum TruncatedResponseLogic {

    /// Значения `finish_reason`/`stop_reason`, означающие обрыв лимитом.
    private static let limitReasons: Set<String> = ["length", "max_tokens", "max_output_tokens"]

    /// - Input: `finish_reason` провайдера (nil — не прислал).
    /// - Output: true, если ответ оборван лимитом вывода.
    /// - What: сравнение без учёта регистра с известными написаниями.
    /// - Dependencies: нет.
    package static func isCutByOutputLimit(finishReason: String?) -> Bool {
        guard let reason = finishReason?.lowercased(), !reason.isEmpty else { return false }
        return limitReasons.contains(reason)
    }

    /// - Input: `finish_reason` и текст ответа.
    /// - Output: true — вызовы инструментов из ответа исполнять нельзя.
    /// - What: ответ оборван лимитом И содержит попытку вызова: последний
    ///   блок почти наверняка неполный, а запись половины файла хуже, чем
    ///   ничего (модель считает файл готовым).
    /// - Dependencies: `WebToolCallRepairLogic.looksLikeToolCallAttempt`.
    package static func mustSuppressToolCalls(finishReason: String?, response: String) -> Bool {
        isCutByOutputLimit(finishReason: finishReason)
            && WebToolCallRepairLogic.looksLikeToolCallAttempt(response)
    }

    /// - Input: сколько токенов успел выдать провайдер и длина ответа в символах.
    /// - Output: безопасный размер одной порции файла в символах (кратно 500).
    /// - What: ~2/3 от фактически влезшего ответа; без данных — 1000.
    /// - Dependencies: нет.
    package static func safeChunkChars(contentChars: Int) -> Int {
        guard contentChars > 0 else { return 1000 }
        let chunk = (contentChars * 2 / 3) / 500 * 500
        return max(500, chunk)
    }

    /// - Input: токены ответа (usage) и длина ответа.
    /// - Output: сообщение модели (английский — язык протокола инструментов).
    /// - What: объясняет, что вызов НЕ исполнен и как писать файл порциями.
    /// - Dependencies: `safeChunkChars`.
    package static func modelFeedback(completionTokens: Int?, contentChars: Int) -> String {
        let limit = completionTokens.map { "\($0) tokens" } ?? "an unknown number of tokens"
        let chunk = safeChunkChars(contentChars: contentChars)
        return """
        Your previous reply was cut off by the provider's output limit (\(limit)) in the middle of a tool call. \
        The call was NOT executed and no file was written or changed. \
        Each reply must stay well under that limit: write a large file in parts. \
        First write_file with only the beginning (at most about \(chunk) characters), \
        then append each next part (at most about \(chunk) characters) with edit_file, \
        using the current last line of the file as "old" and that line plus the new part as "new". \
        Do not repeat parts that are already written. Continue now with the first part.
        """
    }

    /// - Input: токены ответа (usage).
    /// - Output: строка для чата и консоли на языке интерфейса.
    /// - What: пользователь видит, почему вызов не исполнен.
    /// - Dependencies: `L.t`.
    package static func userNote(completionTokens: Int?) -> String {
        let limit = completionTokens.map(String.init) ?? "?"
        return L.t("Provider cut the reply at its output limit (%@ tokens): the unfinished tool call was not executed, the model was asked to write in parts", limit)
    }
}
