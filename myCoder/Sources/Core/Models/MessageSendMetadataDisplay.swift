import Foundation

/// Presentation of an already supplied send-metadata date, not a session
/// database timestamp or verified execution event. Does not inspect a message,
/// model output, prompt, provider configuration or the user's settings.
package struct MessageSendMetadataDisplay {
    package let utcTime: String?
    package let recordedDate: Date?

    package init(sentAt: Date) {
        // Match the supported ISO 8601 year range; reject non-finite dates too.
        guard (-62_135_596_800.0...253_402_300_799.0).contains(sentAt.timeIntervalSince1970) else {
            utcTime = nil
            recordedDate = nil
            return
        }
        recordedDate = sentAt
        let seconds = sentAt.timeIntervalSinceReferenceDate
        let whole = Date(timeIntervalSinceReferenceDate: seconds.rounded(.down))
        let base = Date.ISO8601FormatStyle(timeZone: .gmt).format(whole)
        if let fraction = Self.fractionalDigits(seconds) {
            utcTime = String(base.dropLast()) + "." + fraction + "Z"
        } else {
            utcTime = base
        }
    }

    /// - Input: the recorded Date's original finite reference-second value.
    /// - Output: decimal digits after the corresponding UTC whole second, or nil.
    /// - What: use the shortest round-trippable decimal of the stored value,
    ///   including sub-millisecond values; never append .000 to a whole second.
    /// - Dependencies: Swift Double description and the decimal complement.
    private static func fractionalDigits(_ seconds: Double) -> String? {
        guard seconds != seconds.rounded(.towardZero) else { return nil }
        let scientific = String(abs(seconds)).split(separator: "e", maxSplits: 1)
        let mantissa = scientific[0].split(separator: ".", maxSplits: 1)
        let exponent: Int
        if scientific.count == 2 {
            guard let value = Int(scientific[1]) else { return nil }
            exponent = value
        } else {
            exponent = 0
        }
        let digits = mantissa.joined()
        let point = mantissa[0].count + exponent
        guard point < digits.count else { return nil }
        var fraction = point > 0 ? String(digits.dropFirst(point))
            : String(repeating: "0", count: -point) + digits
        while fraction.last == "0" { fraction.removeLast() }
        guard !fraction.isEmpty else { return nil }
        // A negative non-integral reference interval lies in the preceding UTC second.
        return seconds < 0 ? complementedFraction(fraction) : fraction
    }

    /// - Input: the nonzero decimal fraction of an absolute reference interval.
    /// - Output: digits for one minus that fraction with the same decimal scale.
    /// - What: avoid rounding negative sub-second values into the next UTC second.
    /// - Dependencies: ASCII decimal digits.
    private static func complementedFraction(_ fraction: String) -> String {
        var reversed = Array(fraction.utf8.reversed())
        var carry = 1
        for index in reversed.indices {
            let digit = 9 - Int(reversed[index] - 48) + carry
            reversed[index] = UInt8(48 + digit % 10)
            carry = digit / 10
        }
        return String(decoding: reversed.reversed(), as: UTF8.self)
    }

    /// - Input: the explicit display language.
    /// - Output: metadata time in UTC or a distinct unknown label.
    /// - What: does not infer a date from the current clock or the database.
    /// - Dependencies: LocalizationRuntime's explicit-language resolver.
    package func timeLabel(language: AppLanguage) -> String {
        guard let utcTime else {
            return LocalizationRuntime.t("Send metadata time not recorded", language: language)
        }
        return LocalizationRuntime.t("Send metadata time (UTC)", language: language) + ": " + utcTime
    }

    /// - Input: the exact optional recorded provider/model/variant text.
    /// - Output: original nonblank text or nil for absent/whitespace-only text.
    /// - What: use trimming only to classify visibility; never normalize an ID.
    /// - Dependencies: Foundation whitespace and newline character set.
    package static func nonblankRecordedText(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    /// - Input: a recorded textual parameter and explicit display language.
    /// - Output: its original text, an explicitly recorded blank, or not recorded.
    /// - What: preserve literal nonblank bytes and distinguish blank from absence.
    /// - Dependencies: nonblankRecordedText and exact typed localization keys.
    package static func recordedTextParameter(_ value: String?, language: AppLanguage) -> String {
        guard let value else { return unknownParameter(language: language) }
        return nonblankRecordedText(value)
            ?? AppLocalization.string(.locSendParameterRecordedBlank, language: language)
    }

    /// - Input: a recorded numeric parameter and explicit display language.
    /// - Output: its round-trippable finite decimal value, or unknown.
    /// - What: preserves a recorded zero and small values rather than rounding to two places.
    /// - Dependencies: Swift numeric string conversion and AppLocalization.
    package static func decimalParameter(_ value: Double?, language: AppLanguage) -> String {
        guard let value, value.isFinite else { return unknownParameter(language: language) }
        return String(value)
    }

    /// - Input: an optional recorded integer parameter and explicit display language.
    /// - Output: its literal value (including zero), or unknown.
    /// - What: does not infer a default or provider acceptance from absence.
    /// - Dependencies: Swift integer conversion and AppLocalization.
    package static func integerParameter(_ value: Int?, language: AppLanguage) -> String {
        guard let value else { return unknownParameter(language: language) }
        return String(value)
    }

    /// - Input: explicit display language.
    /// - Output: the label for an absent recorded parameter.
    /// - What: distinguishes unknown from a stored zero or blank string.
    /// - Dependencies: the exact typed key in AppLocalization.
    private static func unknownParameter(language: AppLanguage) -> String {
        AppLocalization.string(.locSendParameterNotRecorded, language: language)
    }

    /// - Input: the explicit display language.
    /// - Output: the scope of the provider/model details shown on the card.
    /// - What: does not attribute execution or independent verification to the recorded send parameters.
    /// - Dependencies: LocalizationRuntime's explicit-language resolver.
    package static func sourceNotice(language: AppLanguage) -> String {
        LocalizationRuntime.t(
            "These are recorded send parameters, not independent proof of who produced or verified the result.",
            language: language
        )
    }

    /// - Input: the explicit display language.
    /// - Output: the historical fields absent from the send-metadata schema.
    /// - What: does not substitute current chat settings, route node IDs or elapsed time.
    /// - Dependencies: all supported application languages.
    package static func requestHistoryNotice(language: AppLanguage) -> String {
        switch language {
        case .english: "The context mode, shift ID and retry attempt are not recorded in these send details."
        case .russian: "Режим контекста, ID смены и номер попытки здесь не записаны."
        case .spanish: "Estos datos de envío no registran el modo de contexto, el ID de la etapa ni el número de intento."
        case .french: "Ces détails d’envoi n’indiquent ni le mode de contexte, ni l’identifiant de la phase, ni le numéro de tentative."
        case .german: "Diese Sendedaten enthalten weder Kontextmodus noch Phasen-ID oder Versuchsnummer."
        case .chineseSimplified: "这些发送详情未记录上下文模式、阶段 ID 或重试次数。"
        case .japanese: "この送信の詳細には、コンテキストモード、フェーズ ID、再試行の試行番号は記録されていません。"
        case .korean: "이 전송 세부 정보에는 컨텍스트 모드, 단계 ID 및 재시도 번호가 기록되어 있지 않습니다."
        case .portuguese: "Estes dados de envio não registam o modo de contexto, o ID da fase nem o número da tentativa."
        case .arabic: "لا تسجل تفاصيل الإرسال هذه وضع السياق أو معرّف المرحلة أو رقم المحاولة."
        }
    }
}
