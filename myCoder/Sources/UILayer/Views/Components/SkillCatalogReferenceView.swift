import Foundation
import SwiftUI
import MyCoderStorage

/// Read-only reference cards from the Storage resource bundle.
/// No management rows, dependency probes, installed skill files or source links.
package struct SkillCatalogReferenceView: View {
    @State private var catalog: AgentResourceCatalogDocument?
    @State private var unavailable = false
    @State private var query = ""
    @State private var category: String?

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
            } else if let catalog {
                browse(catalog)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .onAppear(perform: load)
    }

    /// - Input: only the descriptive catalog read from the Storage bundle.
    /// - Output: the user's search/category and matching plain cards.
    /// - What: exposes declared metadata without dependency checks or installation controls.
    /// - Dependencies: SkillCatalogManualBrowseLogic, AppLocalizationKey.
    private func browse(_ catalog: AgentResourceCatalogDocument) -> some View {
        let matches = SkillCatalogManualBrowseLogic.filter(catalog.skills, query: query, category: category)
        return VStack(alignment: .leading, spacing: 8) {
            TextField(L.t(.locSearchSkills), text: $query)
                .zcodeTextFieldStyle()
            Picker(L.t(.locSkillCatalogCategory), selection: $category) {
                Text(L.t(.locAll)).tag(Optional<String>.none)
                ForEach(SkillCatalogManualBrowseLogic.categories(catalog.skills), id: \.self) { value in
                    Text(value).tag(Optional(value))
                }
            }
            Text(verbatim: "\(L.t(.locSkillCatalogUpdated)): \(SkillCatalogManualBrowseLogic.nonEmpty(catalog.updatedAt) ?? L.t(.locSkillCatalogNotRecorded))")
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
            Text(L.t(.locSkillCatalogVerificationNotRecorded))
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: L.t(.locSkillCatalogMatches).replacingOccurrences(of: "{0}", with: String(matches.count)))
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textMuted)
            if matches.isEmpty {
                Text(L.t(.locSkillCatalogNoMatches))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.textSecondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(matches) { skill in
                        referenceCard(skill)
                    }
                }
            }
        }
    }

    /// - Input: one catalog skill's descriptive fields.
    /// - Output: plain text displaying the card's declared provenance.
    /// - What: unknown version/source remain unknown; no link or action inferred from source text.
    /// - Dependencies: SkillCatalogManualBrowseLogic, Color.mimo.
    private func referenceCard(_ skill: CatalogSkillItem) -> some View {
        let provenance = SkillCatalogManualBrowseLogic.provenance(for: skill)
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: skill.name)
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)
            Text(verbatim: skill.category)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
            Text(verbatim: skill.description)
                .interfaceFont(size: 12)
                .foregroundColor(Color.mimo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "\(L.t(.locSkillCatalogVersion)): \(provenance.version ?? L.t(.locSkillCatalogNotRecorded))")
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "\(L.t(.locSkillCatalogSource)): \(provenance.declaredSource ?? L.t(.locSkillCatalogNotRecorded))")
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
        catalog = nil
        unavailable = true
        guard let decoded = SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle) else { return }
        catalog = decoded
        unavailable = false
    }
}
