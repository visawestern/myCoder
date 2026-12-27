import SwiftUI
import MyCoderCore
import MyCoderStorage

/// A single metadata-only row returned by the local indexed catalog.
@MainActor
struct IndexedSkillMetadataContent: View {
    let hit: VersionedSkillSearchHit
    let language: AppLanguage
    let palette: SkillCatalogReferencePalette
    var checksLoaded = false

    private var labels: SkillCatalogIndexLabels { .localized(language) }
    private var manual: SkillCatalogManualReferenceLabels { .localized(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: hit.name)
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(palette.textPrimary)
            Text(verbatim: hit.summary)
                .interfaceFont(size: 12)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            line(hit.isCurrent ? labels.currentAtRead : labels.otherEdition)
            line(title(.locSkillCatalogVersion) + ": " + shown(hit.versionLabel))
            line(manual.guideID + ": " + hit.guideID)
            line(title(.locSkillCatalogCategory) + ": " + shown(hit.category))
            line(manual.stack + ": " + listed(hit.stack))
            line(manual.task + ": " + listed(hit.tags))
            line(title(.locSkillCatalogDeclaredRequirements) + ": " + listed(hit.declaredRequirements))
            line(title(.locSkillCatalogSource) + ": " + shown(hit.sourceOrigin) + " · " + shown(hit.sourceLocator))
            line(labels.sourceRevision + ": " + shown(hit.sourceRevision))
            line(labels.license + ": " + shown(hit.licenseID))
            line(title(.locSkillCatalogDeclaredAuthor) + ": " + shown(hit.authorDeclared))
            line(labels.imported + ": " + (MessageSendMetadataDisplay(sentAt: hit.importedAt).utcTime ?? unknown))
            if !checksLoaded { line(labels.checksNotLoaded) }
        }
    }

    private var unknown: String { title(.locSkillCatalogNotRecorded) }

    /// - Input: a catalog localization key.
    /// - Output: the translated display label for this view's language.
    /// - What: resolves only the label, not stored edition data.
    /// - Dependencies: AppLocalization and the explicit AppLanguage.
    private func title(_ key: AppLocalizationKey) -> String { AppLocalization.string(key, language: language) }

    /// - Input: an optional recorded metadata value.
    /// - Output: a nonblank stored display string or explicit unknown label.
    /// - What: does not invent absent provenance.
    /// - Dependencies: MessageSendMetadataDisplay and unknown.
    private func shown(_ value: String?) -> String {
        MessageSendMetadataDisplay.nonblankRecordedText(value) ?? unknown
    }

    /// - Input: an optional recorded list.
    /// - Output: unknown, explicitly empty, or joined recorded values.
    /// - What: preserves the distinction between not recorded and explicitly none.
    /// - Dependencies: unknown and localized none-listed label.
    private func listed(_ values: [String]?) -> String {
        guard let values else { return unknown }
        return values.isEmpty ? title(.locSkillCatalogNoneListed) : values.joined(separator: ", ")
    }

    /// - Input: already projected catalog metadata text.
    /// - Output: one passive metadata display row.
    /// - What: presents the literal label with the current palette.
    /// - Dependencies: SkillCatalogReferenceMetadataLine.
    private func line(_ value: String) -> some View {
        SkillCatalogReferenceMetadataLine(label: value, color: palette.textMuted)
    }
}

/// Actual preview of one explicitly fetched exact edition. Rendering plain
/// verbatim characters cannot interpret scripts, tool instructions or links.
@MainActor
struct IndexedSkillBodyContent: View {
    let bodyReceipt: VersionedSkillEditionBody
    let language: AppLanguage
    let palette: SkillCatalogReferencePalette
    private var labels: SkillCatalogIndexLabels { .localized(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            IndexedSkillMetadataContent(hit: bodyReceipt.edition, language: language,
                                        palette: palette, checksLoaded: true)
            if let notice = bodyReceipt.licenseNotice {
                Text(verbatim: notice)
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if bodyReceipt.edition.licenseID == "Apache-2.0" {
                IndexedSkillLegalArtifactsDisclosure(bodyReceipt: bodyReceipt, language: language, palette: palette)
            }
            Divider()
            Text(verbatim: labels.recordedChecks).fontWeight(.medium)
            if bodyReceipt.verifications.isEmpty && !bodyReceipt.hasInvalidVerificationRecords {
                Text(verbatim: AppLocalization.string(.locSkillCatalogVerificationNotRecorded, language: language))
                    .foregroundColor(palette.textMuted)
            } else {
                ForEach(bodyReceipt.verifications, id: \.verificationID) { fact in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: fact.checkKind + " · " + fact.outcome + " · "
                            + (MessageSendMetadataDisplay(sentAt: fact.observedAt).utcTime
                               ?? AppLocalization.string(.locSkillCatalogNotRecorded, language: language)))
                            .fontWeight(.medium)
                        Text(verbatim: fact.environment)
                        Text(verbatim: fact.detail)
                    }
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textSecondary)
                }
            }
            if bodyReceipt.hasInvalidVerificationRecords {
                Text(verbatim: labels.invalidChecks).foregroundColor(palette.textMuted)
            }
            if bodyReceipt.hasMoreVerifications {
                Text(verbatim: labels.earlierChecks).foregroundColor(palette.textMuted)
            }
            Divider()
            ScrollView {
                Text(verbatim: bodyReceipt.markdown)
                    .interfaceFont(size: 12, design: .monospaced)
                    .foregroundColor(palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 120, maxHeight: 380)
        }
        .padding(12)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
