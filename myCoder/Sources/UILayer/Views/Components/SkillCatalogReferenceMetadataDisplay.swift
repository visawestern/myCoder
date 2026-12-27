import MyCoderCore

/// Label formatting for the human-read reference catalogue only. No
/// resource bodies, browsing decisions, verification or source lookups.
package enum SkillCatalogReferenceMetadataDisplay {
    /// - Input: the inventory's already declared update date and language.
    /// - Output: catalogue-level date label; absent stays not recorded.
    /// - What: does not substitute a card's revision or a verification date.
    /// - Dependencies: AppLocalization.
    package static func catalogDate(_ value: String?, language: AppLanguage) -> String {
        label(.locSkillCatalogUpdated, value: value, language: language)
    }

    /// - Input: an existing card's declared provenance and language.
    /// - Output: a date-independent version label for this individual skill.
    /// - What: does not imply a revision of the entire catalogue.
    /// - Dependencies: AppLocalization.
    package static func skillVersion(_ provenance: SkillCatalogDeclaredProvenance, language: AppLanguage) -> String {
        label(.locSkillCatalogVersion, value: provenance.version, language: language)
    }

    /// - Input: an existing card's declared provenance and language.
    /// - Output: the same plain source text already declared by the card.
    /// - What: leaves unknown unknown; no source is opened.
    /// - Dependencies: AppLocalization.
    package static func declaredSource(_ provenance: SkillCatalogDeclaredProvenance, language: AppLanguage) -> String {
        label(.locSkillCatalogSource, value: provenance.declaredSource, language: language)
    }

    /// - Input: an existing card's declared requirements and explicit language.
    /// - Output: literal listed labels, separately from absent or explicitly empty.
    /// - What: an empty list does not establish compatibility or installed dependencies.
    /// - Dependencies: AppLocalization.
    package static func declaredRequirements(_ provenance: SkillCatalogDeclaredProvenance, language: AppLanguage) -> String {
        let value = provenance.declaredRequirements.map { labels in
            labels.isEmpty ? AppLocalization.string(.locSkillCatalogNoneListed, language: language)
                : labels.joined(separator: ", ")
        }
        return label(.locSkillCatalogDeclaredRequirements, value: value, language: language)
    }

    /// - Input: a current passive card and explicit language.
    /// - Output: the original skill author's absent attribution, or no upstream field for a manual-only edition.
    /// - What: a supplementary guide author is not evidence of original authorship.
    /// - Dependencies: original CatalogSkillItem has no author declaration and localized evidence labels.
    package static func originalSkillAuthor(_ card: SkillCatalogReferenceCard, language: AppLanguage) -> String? {
        guard card.manualReference == nil else { return nil }
        return SkillCatalogEvidenceLabels.localized(language).originalSkillAuthor + ": "
            + AppLocalization.string(.locSkillCatalogNotRecorded, language: language)
    }

    /// - Input: one guide edition and explicit language.
    /// - Output: the literal author's label, specifically the guide author for an attached annotation.
    /// - What: preserves manual-only authors, and does not assign guide authorship to the original skill.
    /// - Dependencies: the guide's explicit supplement provenance and AppLocalization.
    package static func guideAuthor(_ manual: SkillCatalogManualReferenceMetadata, language: AppLanguage) -> String {
        let title = manual.supplement == nil ? AppLocalization.string(.locSkillCatalogDeclaredAuthor, language: language)
            : SkillCatalogEvidenceLabels.localized(language).guideAuthor
        return title + ": " + (manual.author ?? AppLocalization.string(.locSkillCatalogNotRecorded, language: language))
    }

    /// - Input: the display label, optional declared value, and explicit language.
    /// - Output: a single provenance line with an honest unknown value.
    /// - What: formats only supplied metadata; does not parse or infer it.
    /// - Dependencies: AppLocalization.
    private static func label(_ key: AppLocalizationKey, value: String?, language: AppLanguage) -> String {
        AppLocalization.string(key, language: language) + ": "
            + (value ?? AppLocalization.string(.locSkillCatalogNotRecorded, language: language))
    }
}
