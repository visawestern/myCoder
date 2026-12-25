import SwiftUI
import MyCoderCore

/// Only literal reference metadata; no links, resource readers or actions.
package struct SkillCatalogReferenceHistoryContent: View {
    package let card: SkillCatalogReferenceCard
    package let language: AppLanguage
    package let palette: SkillCatalogReferencePalette
    @State private var first: SkillCatalogReferenceVersionChoice = .catalogEntry
    @State private var second: SkillCatalogReferenceVersionChoice?
    @State private var pageIndex = 0

    package init(card: SkillCatalogReferenceCard, language: AppLanguage,
                 palette: SkillCatalogReferencePalette) {
        self.card = card
        self.language = language
        self.palette = palette
    }

    package var body: some View {
        if card.referenceArchive.versions.isEmpty {
            historyStatus
        } else {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if card.referenceArchive.hasUnavailableRecords { historyStatus }
                    if card.referenceArchive.pageCount > 1 { pageControls }
                    let options = card.referenceArchive.pickerVersions(page: pageIndex, first: first, second: second)
                    Picker(text(.locSkillCatalogFirstVersion), selection: $first) {
                        choices(options, optional: false)
                    }
                    Picker(text(.locSkillCatalogSecondVersion), selection: $second) {
                        Text(verbatim: text(.locSkillCatalogChooseVersion))
                            .tag(Optional<SkillCatalogReferenceVersionChoice>.none)
                        choices(options, optional: true)
                    }
                    if let second, let pair = card.compareVersions(first, second) {
                        SkillCatalogReferenceVersionComparisonContent(pair: pair, language: language, palette: palette)
                    } else {
                        SkillCatalogReferenceMetadataLine(label: text(.locSkillCatalogChooseDistinctVersions),
                                                          color: palette.textMuted)
                    }
                }
            } label: {
                Text(verbatim: text(.locSkillCatalogCompareVersions))
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textSecondary)
            }
            .onChange(of: card.referenceArchive) { _, _ in
                first = .catalogEntry
                second = nil
                pageIndex = 0
            }
        }
    }

    private var historyStatus: some View {
        SkillCatalogReferenceMetadataLine(
            label: text(card.referenceArchive.hasUnavailableRecords ? .locSkillCatalogHistoryUnavailable
                        : .locSkillCatalogNoOtherVersions),
            color: palette.textMuted)
    }

    private var pageControls: some View {
        let archive = card.referenceArchive
        let display = min(max(0, pageIndex), max(0, archive.pageCount - 1))
        let firstDisplayed = display * SkillCatalogReferenceArchive.pageSize + 1
        let lastDisplayed = min(archive.versions.count, firstDisplayed + SkillCatalogReferenceArchive.pageSize - 1)
        let range = text(.locSkillCatalogPageRange)
            .replacingOccurrences(of: "{0}", with: String(firstDisplayed))
            .replacingOccurrences(of: "{1}", with: String(lastDisplayed))
            .replacingOccurrences(of: "{2}", with: String(archive.versions.count))
        return HStack(spacing: 6) {
            Button(text(.locSkillCatalogPreviousPage)) {
                pageIndex = max(0, display - 1)
            }
            .disabled(display == 0)
            SkillCatalogReferenceMetadataLine(label: range, color: palette.textMuted)
            Spacer(minLength: 0)
            Button(text(.locSkillCatalogNextPage)) {
                pageIndex = min(archive.pageCount - 1, display + 1)
            }
            .disabled(display + 1 >= archive.pageCount)
        }
        .controlSize(.small)
    }

    /// - Input: bounded actual options and whether the picker uses an optional selection.
    /// - Output: current entry plus its actual page/selected labels, no fabricated rows.
    /// - What: uses separate typed tags for the two local comparison controls.
    /// - Dependencies: SwiftUI Picker, actual immutable archive.
    @ViewBuilder
    private func choices(_ options: [SkillCatalogStoredReferenceVersion], optional: Bool) -> some View {
        let choice = SkillCatalogReferenceVersionChoice.catalogEntry
        if optional {
            Text(verbatim: text(.locSkillCatalogCatalogEntry)).tag(Optional(choice))
        } else {
            Text(verbatim: text(.locSkillCatalogCatalogEntry)).tag(choice)
        }
        ForEach(options) { record in
            let stored = SkillCatalogReferenceVersionChoice.stored(record.version)
            if optional {
                Text(verbatim: record.version).tag(Optional(stored))
            } else {
                Text(verbatim: record.version).tag(stored)
            }
        }
    }

    /// - Input: a local UI label key.
    /// - Output: label in the card's explicit language.
    /// - What: no preference or source lookup. - Dependencies: AppLocalization.
    private func text(_ key: AppLocalizationKey) -> String {
        AppLocalization.string(key, language: language)
    }
}

/// The two actual selected records. All labels and payload text remain literal.
package struct SkillCatalogReferenceVersionComparisonContent: View {
    package let pair: SkillCatalogReferenceVersionComparison
    package let language: AppLanguage
    package let palette: SkillCatalogReferencePalette

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            details(pair.first, title: .locSkillCatalogFirstVersion)
            Divider()
            details(pair.second, title: .locSkillCatalogSecondVersion)
        }
    }

    /// - Input: one selected reference entry and its local comparison title.
    /// - Output: the distinct literal fields of that entry.
    /// - What: missing metadata never comes from the adjacent selected version.
    /// - Dependencies: reference labels and explicit palette.
    private func details(_ item: SkillCatalogReferenceVersionDetails, title: AppLocalizationKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: AppLocalization.string(title, language: language))
                .interfaceFont(size: 12, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            Text(verbatim: item.name)
                .interfaceFont(size: 12, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            line(.locSkillCatalogCategory, value: item.category)
            Text(verbatim: item.description)
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            SkillCatalogReferenceMetadataLine(label: SkillCatalogReferenceMetadataDisplay.skillVersion(item.provenance, language: language),
                                              color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(label: SkillCatalogReferenceMetadataDisplay.declaredSource(item.provenance, language: language),
                                              color: palette.textMuted)
            SkillCatalogReferenceMetadataLine(label: SkillCatalogReferenceMetadataDisplay.declaredRequirements(item.provenance, language: language),
                                              color: palette.textMuted)
            line(.locSkillCatalogDeclaredAuthor, value: item.author)
            line(.locSkillCatalogDeclaredEditedAt, value: item.editedAt)
            line(.locSkillCatalogDeclaredVerifiedAt, value: item.verifiedAt)
        }
    }

    /// - Input: one label key and its optional declared value.
    /// - Output: an honest local metadata row.
    /// - What: never substitutes the catalog date or another version.
    /// - Dependencies: explicit language, AppLocalization.
    private func line(_ key: AppLocalizationKey, value: String?) -> some View {
        let title = AppLocalization.string(key, language: language)
        let unknown = AppLocalization.string(.locSkillCatalogNotRecorded, language: language)
        return SkillCatalogReferenceMetadataLine(label: title + ": " + (value ?? unknown), color: palette.textMuted)
    }
}
