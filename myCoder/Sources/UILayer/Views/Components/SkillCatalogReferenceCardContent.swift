import SwiftUI
import MyCoderCore

/// Appearance is supplied to the card; only its existing parent reads the
/// current UI colors. No resource or preference lookup inside the leaf.
package struct SkillCatalogReferencePalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color
    package let surface: Color
    package let border: Color

    package init(textPrimary: Color, textSecondary: Color, textMuted: Color,
                 surface: Color, border: Color) {
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.surface = surface
        self.border = border
    }

    package static var current: SkillCatalogReferencePalette {
        SkillCatalogReferencePalette(
            textPrimary: Color.mimo.textPrimary, textSecondary: Color.mimo.textSecondary,
            textMuted: Color.mimo.textMuted, surface: Color.mimo.surface, border: Color.mimo.border
        )
    }
}

/// The actual metadata row used by the catalogue date and card provenance.
/// Its label is already formatted; it has no actions or metadata lookup.
package struct SkillCatalogReferenceMetadataLine: View {
    package let label: String
    package let color: Color

    package init(label: String, color: Color) {
        self.label = label
        self.color = color
    }

    package var body: some View {
        Text(verbatim: label)
            .interfaceFont(size: 11)
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The actual descriptive card in the manual reference page. The parent
/// passes one visible row, not an inventory loader or operational service.
package struct SkillCatalogReferenceCardContent: View {
    package let card: SkillCatalogReferenceCard
    package let language: AppLanguage
    package let palette: SkillCatalogReferencePalette

    package init(card: SkillCatalogReferenceCard, language: AppLanguage,
                 palette: SkillCatalogReferencePalette) {
        self.card = card
        self.language = language
        self.palette = palette
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: card.name)
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            detailFields
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // The ordinary resource card and an explicitly opened manual edition
    // share the exact same detail fields. Its caller owns the visible heading.
    var detailFields: some View {
        Group {
            Text(verbatim: card.category ?? AppLocalization.string(.locSkillCatalogNotRecorded, language: language))
                .interfaceFont(size: 11)
                .foregroundColor(palette.textMuted)
            Text(verbatim: card.description)
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            SkillCatalogReferenceMetadataLine(
                label: SkillCatalogReferenceMetadataDisplay.skillVersion(card.provenance, language: language),
                color: palette.textMuted
            )
            SkillCatalogReferenceMetadataLine(
                label: SkillCatalogReferenceMetadataDisplay.declaredSource(card.provenance, language: language),
                color: palette.textMuted
            )
            SkillCatalogReferenceMetadataLine(
                label: SkillCatalogReferenceMetadataDisplay.declaredRequirements(card.provenance, language: language),
                color: palette.textMuted
            )
            if let originalAuthor = SkillCatalogReferenceMetadataDisplay.originalSkillAuthor(card, language: language) {
                SkillCatalogReferenceMetadataLine(label: originalAuthor, color: palette.textMuted)
            }
            if let guide = card.guide {
                manualMetadata(guide)
                if let check = card.localCheck {
                    let label = SkillCatalogEvidenceLabels.localized(language).review
                    SkillCatalogReferenceMetadataLine(label: [
                        label + " · " + check.dateUTC + " · " + check.reviewer,
                        check.environment, check.scope, check.result, check.evidence
                    ].joined(separator: "\n"), color: palette.textSecondary)
                    .accessibilityIdentifier("catalog.check." + check.id + "." + check.version)
                }
            }
            if card.manualReference == nil {
                SkillCatalogReferenceHistoryContent(card: card, language: language, palette: palette)
            }
        }
    }
    /// - Input: one already projected manual-only guide edition.
    /// - Output: explicit source type, exact tags and declared author/edit date.
    /// - What: displays no implied installation, compatibility or historical revision.
    /// - Dependencies: literal metadata, supplied language and palette.
    private func manualMetadata(_ manual: SkillCatalogManualReferenceMetadata) -> some View {
        let labels = SkillCatalogManualReferenceLabels.localized(language)
        let unknown = AppLocalization.string(.locSkillCatalogNotRecorded, language: language)
        return VStack(alignment: .leading, spacing: 3) {
            if let note = manual.supplement {
                annotation(note)
            } else {
                SkillCatalogReferenceMetadataLine(label: labels.manual, color: palette.textSecondary)
            }
            SkillCatalogReferenceMetadataLine(label: labels.guideID + ": " + manual.guideID, color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(label: labels.stack + ": " + manual.stackTags.joined(separator: ", "),
                                              color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(label: labels.task + ": " + manual.taskTags.joined(separator: ", "),
                                              color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(
                label: SkillCatalogReferenceMetadataDisplay.guideAuthor(manual, language: language),
                color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(
                label: AppLocalization.string(.locSkillCatalogDeclaredEditedAt, language: language)
                    + ": " + (manual.editedAt ?? unknown), color: palette.textMuted)
            ForEach(Array(manual.stackSupport.lines(language: language).enumerated()), id: \.offset) { index, value in
                SkillCatalogReferenceMetadataLine(label: value, color: index == 1 ? palette.textPrimary : palette.textMuted)
            }
            ForEach(
                Array(SkillCatalogManualGuideSectionsDisplay.lines(manual.guideSections, language: language).enumerated()),
                id: \.offset
            ) { entry in
                SkillCatalogReferenceMetadataLine(label: entry.element, color: palette.textSecondary)
            }
        }
    }

    /// - Input: attribution for matched reference documentation.
    /// - Output: documentation edition, source and scope of the recorded review.
    /// - What: keeps editorial checks separate from actual skill author and runtime compatibility.
    /// - Dependencies: the current palette, language and supplied annotation record.
    private func annotation(_ note: SkillCatalogGuideSupplement.Origin) -> some View {
        let labels = SkillCatalogEvidenceLabels.localized(language)
        return VStack(alignment: .leading, spacing: 3) {
            Divider()
            SkillCatalogReferenceMetadataLine(label: labels.note + " · " + note.revision + " · " + note.source,
                                              color: palette.textPrimary)
            SkillCatalogReferenceMetadataLine(label: labels.review + " · " + note.review.recordedAt
                                              + "\n" + note.review.source + "\n" + note.review.outcome,
                                              color: palette.textMuted)
        }
    }
}
