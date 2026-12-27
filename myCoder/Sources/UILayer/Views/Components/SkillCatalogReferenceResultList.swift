import Foundation
import SwiftUI
import MyCoderCore

/// Actual results of the manual reference browser. Existing catalogue cards
/// retain their ordinary contents; authored editions open only on request.
package struct SkillCatalogReferenceResultList<Style: PrimitiveButtonStyle>: View {
    package let page: SkillCatalogManualPage
    package let presentedRevision: UUID
    package let expandedManualID: String?
    package let comparison: SkillCatalogManualComparisonPresentation?
    package let language: AppLanguage
    package let palette: SkillCatalogReferencePalette
    private let style: (String, UUID) -> Style
    private let onToggle: (String, UUID) -> Void
    private let onCompare: (SkillCatalogManualComparisonAction, SkillCatalogManualComparisonReceipt) -> Void

    package init(page: SkillCatalogManualPage, presentedRevision: UUID, expandedManualID: String?,
                 comparison: SkillCatalogManualComparisonPresentation? = nil,
                 language: AppLanguage, palette: SkillCatalogReferencePalette,
                 style: @escaping (String, UUID) -> Style,
                 onToggle: @escaping (String, UUID) -> Void,
                 onCompare: @escaping (SkillCatalogManualComparisonAction, SkillCatalogManualComparisonReceipt) -> Void = { _, _ in }) {
        self.page = page
        self.presentedRevision = presentedRevision
        self.expandedManualID = expandedManualID
        self.comparison = comparison
        self.language = language
        self.palette = palette
        self.style = style
        self.onToggle = onToggle
        self.onCompare = onCompare
    }

    package var body: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(page.cards) { card in
                if let manual = card.guide {
                    SkillCatalogManualResultCard(card: card, manual: manual,
                        expanded: expandedManualID?.utf8.elementsEqual(card.id.utf8) == true,
                        language: language, palette: palette, style: style(card.id, presentedRevision),
                        onToggle: { onToggle(card.id, presentedRevision) })
                        .id(ManualControlIdentity(cardID: card.id, revision: presentedRevision))
                    if let comparison, comparison.receipt.anchorID.utf8.elementsEqual(card.id.utf8),
                       expandedManualID?.utf8.elementsEqual(card.id.utf8) == true {
                        SkillCatalogManualEditionComparisonContent(presentation: comparison,
                            language: language, palette: palette, style: style, onAction: onCompare)
                    }
                } else {
                    SkillCatalogReferenceCardContent(card: card, language: language, palette: palette)
                }
            }
        }
    }
}

private struct ManualControlIdentity: Hashable {
    let cardID: String
    let revision: UUID
}

/// One compact result and its explicitly disclosed detail. Neither path
/// interprets guide text or selects a skill for the agent.
private struct SkillCatalogManualResultCard<Style: PrimitiveButtonStyle>: View {
    let card: SkillCatalogReferenceCard
    let manual: SkillCatalogManualReferenceMetadata
    let expanded: Bool
    let language: AppLanguage
    let palette: SkillCatalogReferencePalette
    let style: Style
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: card.name)
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: onToggle) {
                    HStack(spacing: 4) {
                        Text(verbatim: AppLocalization.string(
                            expanded ? .locPanelCollapseSection : .locPanelExpandSection, language: language))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .interfaceFont(size: 11)
                }
                .buttonStyle(style)
                .controlSize(.small)
            }
            if expanded {
                SkillCatalogReferenceCardContent(card: card, language: language, palette: palette).detailFields
            } else {
                compactDetails
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var compactDetails: some View {
        let labels = SkillCatalogManualReferenceLabels.localized(language)
        return Group {
            Text(verbatim: manual.supplement == nil ? labels.manual : SkillCatalogEvidenceLabels.localized(language).note)
                .interfaceFont(size: 11)
                .foregroundColor(palette.textMuted)
            Text(verbatim: card.category ?? AppLocalization.string(.locSkillCatalogNotRecorded, language: language))
                .interfaceFont(size: 11)
                .foregroundColor(palette.textMuted)
            Text(verbatim: preview)
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
                .lineLimit(2)
            SkillCatalogReferenceMetadataLine(
                label: SkillCatalogReferenceMetadataDisplay.skillVersion(card.provenance, language: language),
                color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(
                label: labels.stack + ": " + manual.stackTags.joined(separator: ", "), color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(
                label: labels.task + ": " + manual.taskTags.joined(separator: ", "), color: palette.textMuted)
        }
    }

    private var preview: String {
        let limited = card.description.prefix(180)
        return String(limited) + (limited.endIndex == card.description.endIndex ? "" : "…")
    }
}
