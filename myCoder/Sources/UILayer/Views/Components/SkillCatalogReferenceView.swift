import Foundation
import SwiftUI
import MyCoderStorage

/// Read-only reference cards from the Storage resource bundle.
/// No management rows, dependency probes, installed skill files or source links.
package struct SkillCatalogReferenceView: View {
    @State private var browser: SkillCatalogManualBrowseState?
    @State private var unavailable = false

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t(.locSkillCatalogReferenceDescription))
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if unavailable {
                Text(L.t(.locSkillCatalogReferenceUnavailable))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.error)
            } else if let browser {
                browse(browser)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .onAppear(perform: load)
    }

    /// - Input: the current manual browser and its already calculated reference page.
    /// - Output: manual search/category, stable match count and one bounded page.
    /// - What: redraws do not perform searches; explicit filter changes reset page index.
    /// - Dependencies: SkillCatalogManualBrowseState, AppLocalizationKey.
    private func browse(_ state: SkillCatalogManualBrowseState) -> some View {
        let inventory = state.inventory
        let page = state.page
        return VStack(alignment: .leading, spacing: 8) {
            TextField(L.t(.locSearchSkills), text: Binding(
                get: { browser?.selection.query ?? "" }, set: { browser?.setQuery($0) }
            ))
            .zcodeTextFieldStyle()
            Picker(L.t(.locSkillCatalogCategory), selection: Binding(
                get: { browser?.selection.category }, set: { browser?.setCategory($0) }
            )) {
                Text(L.t(.locAll)).tag(Optional<String>.none)
                ForEach(inventory.categories, id: \.self) { value in
                    Text(verbatim: value).tag(Optional(value))
                }
            }
            Text(verbatim: SkillCatalogReferenceMetadataDisplay.catalogDate(
                inventory.updatedAt, language: LocalizationRuntime.currentLanguage
            ))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(L.t(.locSkillCatalogVerificationNotRecorded))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if inventory.invalidCount > 0 {
                Text(verbatim: L.t(.locSkillCatalogInvalidCards)
                    .replacingOccurrences(of: "{0}", with: String(inventory.invalidCount)))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: L.t(.locSkillCatalogMatches).replacingOccurrences(of: "{0}", with: String(page.totalMatches)))
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textMuted)
            if page.cards.isEmpty {
                Text(L.t(.locSkillCatalogNoMatches))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.textSecondary)
            } else {
                pageControls(page, presentedRevision: state.revision)
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(page.cards) { skill in
                        referenceCard(skill)
                    }
                }
            }
        }
    }

    /// - Input: the presented reference slice, count and its local revision.
    /// - Output: explicit local navigation buttons and displayed range.
    /// - What: navigates only while these controls still represent the current page.
    /// - Dependencies: SkillCatalogManualBrowseState, AppLocalizationKey.
    private func pageControls(_ page: SkillCatalogManualPage, presentedRevision: UUID) -> some View {
        let range = L.t(.locSkillCatalogPageRange)
            .replacingOccurrences(of: "{0}", with: String(page.firstDisplayed))
            .replacingOccurrences(of: "{1}", with: String(page.lastDisplayed))
            .replacingOccurrences(of: "{2}", with: String(page.totalMatches))
        return HStack(spacing: 10) {
            Button(L.t(.locSkillCatalogPreviousPage)) {
                browser?.selectPage(page.pageIndex - 1, presentedRevision: presentedRevision)
            }
            .disabled(page.pageIndex == 0)
            Text(verbatim: range)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
            Spacer(minLength: 0)
            Button(L.t(.locSkillCatalogNextPage)) {
                browser?.selectPage(page.pageIndex + 1, presentedRevision: presentedRevision)
            }
            .disabled(page.pageIndex + 1 >= page.pageCount)
        }
        .controlSize(.small)
    }

    /// - Input: one catalog skill's descriptive fields.
    /// - Output: plain text displaying the card's declared provenance.
    /// - What: unknown version/source remain unknown; no link or action inferred from source text.
    /// - Dependencies: SkillCatalogManualBrowseLogic, Color.mimo.
    private func referenceCard(_ skill: SkillCatalogReferenceCard) -> some View {
        let provenance = skill.provenance
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: skill.name)
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)
            Text(verbatim: skill.category ?? L.t(.locSkillCatalogNotRecorded))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
            Text(verbatim: skill.description)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: SkillCatalogReferenceMetadataDisplay.skillVersion(
                provenance, language: LocalizationRuntime.currentLanguage
            ))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: SkillCatalogReferenceMetadataDisplay.declaredSource(
                provenance, language: LocalizationRuntime.currentLanguage
            ))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// - Input: none.
    /// - Output: Storage-bundled metadata or visible unavailable state (not an empty catalog).
    /// - What: reads only the named JSON inside the Storage bundle. No other
    ///   bundle fallback, user directories, dependency checks or error logging.
    /// - Dependencies: AgentResourceCatalog.catalogBundle, AgentResourceCatalog.load(from:).
    private func load() {
        browser = nil
        unavailable = true
        guard let decoded = SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle) else { return }
        let inventory = SkillCatalogManualInventory(skills: decoded.skills, updatedAt: decoded.updatedAt)
        browser = SkillCatalogManualBrowseState(inventory: inventory)
        unavailable = false
    }
}
