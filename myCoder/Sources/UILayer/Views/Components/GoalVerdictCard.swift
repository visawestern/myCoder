import SwiftUI
import MyCoderCore
import MyCoderServices

/// Сообщённый вердикт в чате: компактный чип и исходные замечания.
/// Сами поля JSON не доказывают независимость проверяющего или выполнение
/// работы. Это представление сообщения, а не состояние приёмки.
package struct GoalVerdictCard: View {
    package let presentation: GoalVerdictPresentationLogic.Presentation

    package var body: some View {
        GoalVerdictCardContent(presentation: presentation, language: LocalizationRuntime.currentLanguage,
                               palette: .current, style: PlainButtonStyle())
    }
}

/// The real card's colors, supplied at its presentation boundary.
package struct GoalVerdictCardPalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color
    package let surface: Color
    package let border: Color

    package init(textPrimary: Color, textSecondary: Color, textMuted: Color, surface: Color, border: Color) {
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.surface = surface
        self.border = border
    }

    package static var current: Self {
        Self(textPrimary: Color.mimo.textPrimary, textSecondary: Color.mimo.textSecondary,
             textMuted: Color.mimo.textMuted, surface: Color.mimo.surface, border: Color.mimo.border)
    }
}

/// The real reported-verdict disclosure UI, with its display dependencies
/// supplied explicitly. The ordinary parent retains the same plain button
/// style; an isolated host can mount this content without profile access.
package struct GoalVerdictCardContent<Style: PrimitiveButtonStyle>: View {
    package let presentation: GoalVerdictPresentationLogic.Presentation
    package let language: AppLanguage
    package let palette: GoalVerdictCardPalette
    package let style: Style

    package init(presentation: GoalVerdictPresentationLogic.Presentation, language: AppLanguage,
                 palette: GoalVerdictCardPalette, style: Style) {
        self.presentation = presentation
        self.language = language
        self.palette = palette
        self.style = style
    }

    @State private var expanded = false

    private var tint: Color { palette.textSecondary }

    private var title: String { presentation.title(language: language) }
    private var sourceNotice: String { presentation.sourceNotice(language: language) }

    private var disclosureHint: String {
        expanded ? LocalizationRuntime.t("Collapse verdict", language: language)
            : LocalizationRuntime.t(AppLocalizationKey.locGoalVerdictShowDetails.rawValue, language: language)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "text.bubble.fill")
                        .interfaceFont(size: 13)
                        .foregroundColor(tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .interfaceFont(size: 12, weight: .semibold)
                            .foregroundColor(palette.textPrimary)
                        Text(sourceNotice)
                            .interfaceFont(size: 11)
                            .foregroundColor(palette.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .interfaceFont(size: 9, weight: .semibold)
                        .foregroundColor(palette.textMuted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(tint.opacity(0.14))
                )
                .overlay(
                    Capsule().stroke(tint.opacity(0.45), lineWidth: 0.8)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(style)
            .accessibilityLabel(Text(verbatim: "\(title). \(sourceNotice)"))
            .accessibilityHint(Text(disclosureHint))
            .help(disclosureHint)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !presentation.notDone.isEmpty {
                        Text(LocalizationRuntime.t(AppLocalizationKey.locGoalVerdictReportedGaps.rawValue, language: language))
                            .interfaceFont(size: 11, weight: .semibold)
                            .foregroundColor(palette.textSecondary)
                        ForEach(Array(presentation.notDone.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•")
                                    .interfaceFont(size: 11)
                                    .foregroundColor(tint)
                                Text(item)
                                    .interfaceFont(size: 11)
                                    .foregroundColor(palette.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if !presentation.reason.isEmpty {
                        Text(LocalizationRuntime.t(AppLocalizationKey.locGoalVerdictReportedReason.rawValue, language: language))
                            .interfaceFont(size: 11, weight: .semibold)
                            .foregroundColor(palette.textSecondary)
                            .padding(.top, presentation.notDone.isEmpty ? 0 : 2)
                        Text(presentation.reason)
                            .interfaceFont(size: 11)
                            .foregroundColor(palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(palette.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(palette.border.opacity(0.6), lineWidth: 0.5)
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
