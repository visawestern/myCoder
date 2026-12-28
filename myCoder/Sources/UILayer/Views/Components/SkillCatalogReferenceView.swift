import Foundation
import SwiftUI
import MyCoderCore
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
    /// - Output: manual search/category/version, stable match count and one bounded page.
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
            Picker(L.t(.locSkillCatalogVersion), selection: Binding(
                get: { browser?.selection.versionFilter ?? .all },
                set: { browser?.setVersionFilter($0) }
            )) {
                Text(L.t(.locAll)).tag(SkillCatalogManualVersionFilter.all)
                Text(L.t(.locSkillCatalogNotRecorded)).tag(SkillCatalogManualVersionFilter.unrecorded)
                ForEach(inventory.declaredVersions, id: \.self) { value in
                    Text(verbatim: value).tag(SkillCatalogManualVersionFilter.declared(value))
                }
            }
            manualFilters(inventory)
            SkillCatalogReferenceMetadataLine(
                label: SkillCatalogReferenceMetadataDisplay.catalogDate(
                    inventory.updatedAt, language: LocalizationRuntime.currentLanguage
                ),
                color: Color.mimo.textMuted
            )
            Text(verbatim: SkillCatalogEvidenceLabels.localized(LocalizationRuntime.currentLanguage).scope)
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
            matchList(page, presentedRevision: state.revision, expandedManualID: state.expandedManualID,
                      comparison: state.comparisonPresentation)
        }
    }

    /// - Input: the already calculated page and its display revision.
    /// - Output: match count, empty state or bounded lazy page with navigation.
    /// - What: renders existing results without searching or mutating selection.
    /// - Dependencies: pageControls and SkillCatalogReferenceResultList.
    @ViewBuilder
    private func matchList(_ page: SkillCatalogManualPage, presentedRevision: UUID,
                           expandedManualID: String?, comparison: SkillCatalogManualComparisonPresentation?) -> some View {
        Text(verbatim: L.t(.locSkillCatalogMatches).replacingOccurrences(of: "{0}", with: String(page.totalMatches)))
            .interfaceFont(size: 12)
            .foregroundColor(Color.mimo.textMuted)
        if page.cards.isEmpty {
            Text(L.t(.locSkillCatalogNoMatches))
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textSecondary)
        } else {
            pageControls(page, presentedRevision: presentedRevision)
            SkillCatalogReferenceResultList(page: page, presentedRevision: presentedRevision,
                expandedManualID: expandedManualID, comparison: comparison, language: LocalizationRuntime.currentLanguage,
                palette: .current, style: { _, _ in DefaultButtonStyle() },
                onToggle: { id, revision in
                    browser?.toggleManualDetail(cardID: id, presentedRevision: revision)
                }, onCompare: { action, receipt in
                    browser?.applyManualComparison(action, presented: receipt)
                })
        }
    }

    /// - Input: already projected authored reference tags and counts.
    /// - Output: literal exact stack/task pickers and source-specific count.
    /// - What: filters only manually declared tags, not an installed skill or agent context.
    /// - Dependencies: SkillCatalogManualBrowseState and passive localized labels.
    @ViewBuilder
    private func manualFilters(_ inventory: SkillCatalogManualInventory) -> some View {
        let labels = SkillCatalogManualReferenceLabels.localized(LocalizationRuntime.currentLanguage)
        if inventory.manualReferencesUnavailable {
            Text(verbatim: labels.unavailable)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.warning)
        }
        if inventory.manualReferenceCount > 0 {
            Text(verbatim: "\(labels.catalogCount): \(inventory.catalogEntryCount) · \(labels.manual): \(inventory.manualReferenceCount)")
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !inventory.stackTags.isEmpty {
            Picker(labels.stack, selection: Binding(
                get: { browser?.selection.stack }, set: { browser?.setStack($0) }
            )) {
                Text(L.t(.locAll)).tag(Optional<String>.none)
                ForEach(inventory.stackTags, id: \.self) { value in
                    Text(verbatim: value).tag(Optional(value))
                }
            }
        }
        if !inventory.taskTags.isEmpty {
            Picker(labels.task, selection: Binding(
                get: { browser?.selection.task }, set: { browser?.setTask($0) }
            )) {
                Text(L.t(.locAll)).tag(Optional<String>.none)
                ForEach(inventory.taskTags, id: \.self) { value in
                    Text(verbatim: value).tag(Optional(value))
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

    /// - Input: none.
    /// - Output: Storage-bundled metadata or visible unavailable state (not an empty catalog).
    /// - What: reads only the named JSON inside the Storage bundle. No other
    ///   bundle fallback, user directories, dependency checks or error logging.
    /// - Dependencies: AgentResourceCatalog.catalogBundle, AgentResourceCatalog.load(from:).
    private func load() {
        browser = nil
        unavailable = true
        guard let decoded = SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle) else { return }
        let inventory = SkillCatalogManualInventory(skills: decoded.skills, updatedAt: decoded.updatedAt,
                                                    referenceHistory: decoded.referenceHistory,
                                                    manualReferences: decoded.manualReferences,
                                                    skillGuides: decoded.skillGuides, checks: decoded.checks)
        browser = SkillCatalogManualBrowseState(inventory: inventory)
        unavailable = false
    }
}
