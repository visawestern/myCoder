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
        utcTime = Date.ISO8601FormatStyle(timeZone: .gmt).format(sentAt)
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
    /// - Output: the label for an absent recorded numeric parameter.
    /// - What: distinguishes unknown from a stored zero.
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
}
