import SwiftUI
import MyCoderCore

/// Explicit appearance for the passive sender metadata leaves. The ordinary
/// footer supplies the existing colors; isolated fixtures supply their own.
package struct MessageSendInfoPalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color
    package let surfaceHover: Color
    package let border: Color
    package let background: Color

    package init(textPrimary: Color, textSecondary: Color, textMuted: Color,
                 surfaceHover: Color, border: Color, background: Color) {
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.surfaceHover = surfaceHover
        self.border = border
        self.background = background
    }

    static var current: MessageSendInfoPalette {
        .init(textPrimary: Color.mimo.textPrimary, textSecondary: Color.mimo.textSecondary,
              textMuted: Color.mimo.textMuted, surfaceHover: Color.mimo.surfaceHover,
              border: Color.mimo.border, background: Color.mimo.background)
    }
}

/// Telegram-style sender line. Every existing metadata record can be opened,
/// even if it has no provider, model or customization chips.
package struct MessageSendInfoFooter: View {
    package let info: MessageSendInfo
    @State private var showCard = false

    package var body: some View {
        let language = LocalizationRuntime.currentLanguage
        let palette = MessageSendInfoPalette.current
        MessageSendInfoFooterContent(info: info, language: language, palette: palette,
                                     style: PlainButtonStyle(), onOpen: { showCard = true })
            .popover(isPresented: $showCard) {
                MessageSendInfoCard(info: info)
            }
    }
}

/// Localized passive footer labels, with recorded provider/model IDs kept literal.
package enum MessageSendInfoFooterLocalization {
    /// - Input: recorded provider ID and explicit language.
    /// - Output: localized tooltip with the unchanged ID.
    /// - What: no provider lookup or ID normalization.
    /// - Dependencies: AppLocalization.
    package static func providerTooltip(_ recordedID: String, language: AppLanguage) -> String {
        AppLocalization.string(.locProvider, language: language) + ": " + recordedID
    }

    /// - Input: recorded model ID and explicit language.
    /// - Output: localized tooltip with the unchanged ID.
    /// - What: no model lookup or ID normalization.
    /// - Dependencies: AppLocalization.
    package static func modelTooltip(_ recordedID: String, language: AppLanguage) -> String {
        AppLocalization.string(.locModelPlaceholder, language: language) + ": " + recordedID
    }

    /// - Input: the current explicit presentation language.
    /// - Output: the existing short and full parameter labels.
    /// - What: no claim of dispatched parameter values.
    /// - Dependencies: AppLocalization.
    package static func parameterChip(language: AppLanguage) -> (label: String, tooltip: String) {
        (AppLocalization.string(.locParams, language: language),
         AppLocalization.string(.locParameters, language: language))
    }
}

/// Actual compact controls, with a single explicit passive detail action.
/// These are already supplied send parameters, not an actual dispatch log.
package struct MessageSendInfoFooterContent<Style: PrimitiveButtonStyle>: View {
    package let info: MessageSendInfo
    package let language: AppLanguage
    package let palette: MessageSendInfoPalette
    private let style: Style
    private let onOpen: () -> Void

    package init(info: MessageSendInfo, language: AppLanguage, palette: MessageSendInfoPalette,
                 style: Style, onOpen: @escaping () -> Void) {
        self.info = info
        self.language = language
        self.palette = palette
        self.style = style
        self.onOpen = onOpen
    }

    private var isCustomized: Bool {
        info.temperature != nil || info.topP != nil || info.maxTokens != nil
            || !(info.systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || info.variant != nil
    }

    package var body: some View {
        let display = MessageSendMetadataDisplay(sentAt: info.sentAt)
        let provider = MessageSendMetadataDisplay.nonblankRecordedText(info.providerID)
        let model = MessageSendMetadataDisplay.nonblankRecordedText(info.modelID)
        HStack(spacing: 6) {
            Text(verbatim: display.recordedDate?.formatted(date: .omitted, time: .shortened)
                ?? display.timeLabel(language: language))
                .interfaceFont(size: 10)
                .foregroundColor(palette.textMuted)
                .lineLimit(1)
                .help(Text(verbatim: display.timeLabel(language: language)))

            if let provider {
                chip(icon: "network", label: provider,
                     tooltip: MessageSendInfoFooterLocalization.providerTooltip(provider, language: language))
            }
            if let model {
                chip(icon: "cpu", label: model,
                     tooltip: MessageSendInfoFooterLocalization.modelTooltip(model, language: language))
            }
            if isCustomized {
                let labels = MessageSendInfoFooterLocalization.parameterChip(language: language)
                chip(icon: "slider.horizontal.3", label: labels.label, tooltip: labels.tooltip)
            }
            if provider == nil, model == nil, !isCustomized {
                let details = LocalizationRuntime.t("Message details", language: language)
                // Keep the sole details affordance readable; the timestamp
                // may truncate in a narrow row and retains its exact help.
                chip(icon: "info.circle", label: details, tooltip: details)
                    .layoutPriority(1)
            }
        }
        .padding(.top, 2)
    }

    /// - Input: icon, label and tooltip.
    /// - Output: the actual passive details Button.
    /// - What: opens the existing record; does not fetch or execute anything.
    /// - Dependencies: supplied appearance, style and onOpen.
    private func chip(icon: String, label: String, tooltip: String) -> some View {
        Button(action: onOpen) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .interfaceFont(size: 9)
                Text(verbatim: label)
                    .interfaceFont(size: 10, design: .monospaced)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.surfaceHover.opacity(0.6))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(palette.border.opacity(0.6), lineWidth: 1))
            .foregroundColor(palette.textSecondary)
        }
        .buttonStyle(style)
        .help(Text(verbatim: tooltip))
    }
}

/// The existing ordinary popover always uses the current application appearance.
package struct MessageSendInfoCard: View {
    package let info: MessageSendInfo

    package var body: some View {
        MessageSendInfoCardContent(info: info, language: LocalizationRuntime.currentLanguage,
                                   palette: MessageSendInfoPalette.current)
    }
}

/// Actual content of the send metadata popover. It displays only the
/// existing record; no additional prompt, tool or execution data is obtained.
package struct MessageSendInfoCardContent: View {
    package let info: MessageSendInfo
    package let language: AppLanguage
    package let palette: MessageSendInfoPalette

    package init(info: MessageSendInfo, language: AppLanguage, palette: MessageSendInfoPalette) {
        self.info = info
        self.language = language
        self.palette = palette
    }

    package var body: some View {
        let display = MessageSendMetadataDisplay(sentAt: info.sentAt)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: LocalizationRuntime.t("Message details", language: language))
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            if let date = display.recordedDate {
                row(LocalizationRuntime.t("Sent", language: language), date.formatted(date: .abbreviated, time: .standard))
            }
            Text(verbatim: display.timeLabel(language: language))
                .interfaceFont(size: 11)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: MessageSendMetadataDisplay.sourceNotice(language: language))
                .interfaceFont(size: 11)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let recorded = info.recordedContextCollection {
                let labels = RecordedContextCollectionLabels(fact: recorded, language: language)
                Text(verbatim: labels.details)
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: labels.limitation)
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: MessageSendMetadataDisplay.requestHistoryNotice(language: language))
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            parameterRows
        }
        .padding(14)
        .frame(minWidth: 260)
        .background(palette.background)
    }

    private var parameterRows: some View {
        Group {
            row(AppLocalization.string(.locProvider, language: language),
                MessageSendMetadataDisplay.recordedTextParameter(info.providerID, language: language))
            row(LocalizationRuntime.t("Model", language: language),
                MessageSendMetadataDisplay.recordedTextParameter(info.modelID, language: language))
            if let variant = info.variant {
                row(LocalizationRuntime.t("Variant", language: language),
                    MessageSendMetadataDisplay.recordedTextParameter(variant, language: language))
            }
            row(AppLocalization.string(.locTemperature, language: language),
                MessageSendMetadataDisplay.decimalParameter(info.temperature, language: language))
            row(AppLocalization.string(.locTopP, language: language),
                MessageSendMetadataDisplay.decimalParameter(info.topP, language: language))
            row(AppLocalization.string(.locMaxTokens, language: language),
                MessageSendMetadataDisplay.integerParameter(info.maxTokens, language: language))
            if let system = info.systemPrompt, !system.isEmpty {
                row(LocalizationRuntime.t("System", language: language), system)
            }
        }
    }

    /// - Input: label and already recorded display value.
    /// - Output: a bounded, selectable metadata row.
    /// - What: preserves the existing four-line limit for stored text.
    /// - Dependencies: supplied palette and interface font.
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(verbatim: label)
                .interfaceFont(size: 11, weight: .medium)
                .foregroundColor(palette.textMuted)
                .frame(width: 78, alignment: .leading)
            Text(verbatim: value)
                .interfaceFont(size: 11)
                .foregroundColor(palette.textSecondary)
                .textSelection(.enabled)
                .lineLimit(4)
            Spacer(minLength: 0)
        }
    }
}
