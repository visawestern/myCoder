import Foundation

/// Presentation of an already supplied send-metadata date, not a session
/// database timestamp or verified execution event. Does not inspect a message,
/// model output, prompt, provider configuration or the user's settings.
package struct MessageSendMetadataDisplay {
    package let utcTime: String?

    package init(sentAt: Date) {
        // Match the supported ISO 8601 year range; reject non-finite dates too.
        guard (-62_135_596_800.0...253_402_300_799.0).contains(sentAt.timeIntervalSince1970) else {
            utcTime = nil
            return
        }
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
