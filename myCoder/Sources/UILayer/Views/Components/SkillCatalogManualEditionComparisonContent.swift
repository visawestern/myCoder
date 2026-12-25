import SwiftUI
import MyCoderCore

/// Explicitly selected same-guide editions. The opened detail is the first;
/// the second is always a new user choice, never an activation.
package struct SkillCatalogManualEditionComparisonContent<Style: PrimitiveButtonStyle>: View {
    package let presentation: SkillCatalogManualComparisonPresentation
    package let language: AppLanguage
    package let palette: SkillCatalogReferencePalette
    let style: (String, UUID) -> Style
    let onAction: (SkillCatalogManualComparisonAction, SkillCatalogManualComparisonReceipt) -> Void

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: text(.locSkillCatalogCompareVersions))
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            SkillCatalogReferenceMetadataLine(
                label: text(.locSkillCatalogFirstVersion) + ": " + (presentation.anchor.provenance.version
                    ?? text(.locSkillCatalogNotRecorded)), color: palette.textMuted)
            Text(verbatim: text(.locSkillCatalogSecondVersion))
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
            optionButtons
            if presentation.pageCount > 1 { pageControls }
            if let second = presentation.second {
                button("clear", title: text(.locPanelCollapseSection), action: .clear)
                editionPair(second)
            } else {
                SkillCatalogReferenceMetadataLine(label: text(.locSkillCatalogChooseDistinctVersions),
                                                  color: palette.textMuted)
            }
        }
        .padding(12)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var optionButtons: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6, alignment: .leading)],
                  alignment: .leading, spacing: 6) {
            ForEach(presentation.options) { option in
                let selected = presentation.second?.id.utf8.elementsEqual(option.id.utf8) == true
                button("edition:" + option.id,
                       title: (selected ? "✓ " : "") + (option.provenance.version ?? text(.locSkillCatalogNotRecorded)),
                       action: .choose(option.id))
            }
        }
    }

    private var pageControls: some View {
        let range = text(.locSkillCatalogPageRange)
            .replacingOccurrences(of: "{0}", with: String(presentation.firstDisplayed))
            .replacingOccurrences(of: "{1}", with: String(presentation.lastDisplayed))
            .replacingOccurrences(of: "{2}", with: String(presentation.totalOptions))
        return HStack(spacing: 8) {
            button("previous", title: text(.locSkillCatalogPreviousPage), action: .selectPage(presentation.pageIndex - 1))
                .disabled(presentation.pageIndex == 0)
            SkillCatalogReferenceMetadataLine(label: range, color: palette.textMuted)
            Spacer(minLength: 0)
            button("next", title: text(.locSkillCatalogNextPage), action: .selectPage(presentation.pageIndex + 1))
                .disabled(presentation.pageIndex + 1 >= presentation.pageCount)
        }
    }

    /// - Input: one explicit local comparison control and its label/action.
    /// - Output: real Button capturing the exact presented comparison receipt.
    /// - What: only the current browser can accept a local version choice.
    /// - Dependencies: bounded comparison state and supplied button style.
    private func button(_ id: String, title: String, action: SkillCatalogManualComparisonAction) -> some View {
        let control = "manual-comparison:" + id
        let receipt = presentation.receipt
        return Button(action: { onAction(action, receipt) }) {
            Text(verbatim: title)
                .interfaceFont(size: 11)
        }
        .buttonStyle(style(control, receipt.controlsRevision))
        .controlSize(.small)
        .id(ControlIdentity(id: control, revision: receipt.controlsRevision))
    }

    /// - Input: the selected second edition, never inferred or installed.
    /// - Output: original and selected literal cards, side-by-side when space permits.
    /// - What: preserves each own provenance and unknown date; stacks on narrow screens.
    /// - Dependencies: existing passive SkillCatalogReferenceCardContent.
    private func editionPair(_ second: SkillCatalogReferenceCard) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                edition(presentation.anchor, title: .locSkillCatalogFirstVersion)
                edition(second, title: .locSkillCatalogSecondVersion)
            }
            .frame(minWidth: 640)
            VStack(alignment: .leading, spacing: 8) {
                edition(presentation.anchor, title: .locSkillCatalogFirstVersion)
                edition(second, title: .locSkillCatalogSecondVersion)
            }
        }
    }

    /// - Input: distinct edition and its column title.
    /// - Output: exact original passive detail fields, with no merged provenance.
    /// - What: shows unknown verification from the existing manual-card view.
    /// - Dependencies: explicit language, palette and card content.
    private func edition(_ card: SkillCatalogReferenceCard, title: AppLocalizationKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: text(title))
                .interfaceFont(size: 12, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            SkillCatalogReferenceCardContent(card: card, language: language, palette: palette)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// - Input: a fixed local UI label key.
    /// - Output: existing localized text, not inferred content.
    /// - What: leaves localization independent of literal version labels.
    /// - Dependencies: AppLocalization and explicit language.
    private func text(_ key: AppLocalizationKey) -> String {
        AppLocalization.string(key, language: language)
    }

    private struct ControlIdentity: Hashable {
        let id: String
        let revision: UUID
    }
}
