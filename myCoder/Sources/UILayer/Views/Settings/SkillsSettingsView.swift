import SwiftUI
import MyCoderCore

private enum SkillsLibrarySection: Hashable {
    case installed, bundledReference, versioned
}

package struct SkillsSettingsView: View {
    @EnvironmentObject package var appState: AppState
    @State private var searchQuery = ""
    @State private var skills: [SkillEntry] = []
    @State private var librarySection = SkillsLibrarySection.installed

    private var filtered: [SkillEntry] {
        AgentResourcesLoader.filterSkills(skills, query: searchQuery)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L.t(AppLocalizationKey.locSkills))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)

            let libraryLabels = VersionedSkillLibraryLabels.localized(LocalizationRuntime.currentLanguage)
            Picker(L.t(.locSkills), selection: $librarySection) {
                Text(verbatim: libraryLabels.installed).tag(SkillsLibrarySection.installed)
                Text(L.t(.locSkillCatalogReferenceOnly)).tag(SkillsLibrarySection.bundledReference)
                Text(verbatim: libraryLabels.library).tag(SkillsLibrarySection.versioned)
            }
            .pickerStyle(.menu)
            .labelsHidden()

            if librarySection == .versioned {
                // Only this explicitly opened local library provisions the
                // approved pinned manual seed. It does not use the active registry.
                VersionedSkillLibraryView(database: appState.databaseBridge.db,
                                          provisioner: appState.environment.skillLibraryProvisioner)
                    .id(ObjectIdentifier(appState.databaseBridge.db))
            } else if librarySection == .bundledReference {
                // Original bundled reference source, including all historical
                // catalogue cards and annotations, unchanged and separately readable.
                SkillCatalogReferenceView()
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    Text(L.t(AppLocalizationKey.locBrowseTheLibraryAndInstallSkillsOneClickManageL))
                        .interfaceFont(size: 14)
                        .foregroundColor(Color.mimo.textSecondary)

                    if !appState.supportsToolcallForSelection {
                        Text(L.t(AppLocalizationKey.locToolsUnavailableForTheCurrentModelProvider))
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.warning)
                    }

                    TextField(L.t(AppLocalizationKey.locSearchSkills), text: $searchQuery)
                        .zcodeTextFieldStyle()

                    AgentResourceLibraryView(
                        mode: .skills,
                        searchQuery: searchQuery,
                        onInstalled: reloadSkills
                    )

                    Text(L.t(AppLocalizationKey.locInstalledCount).replacingOccurrences(of: "{0}", with: "\(filtered.count)"))
                        .interfaceFont(size: 12, weight: .semibold)
                        .foregroundColor(Color.mimo.textMuted)

                    if filtered.isEmpty {
                        settingsEmptyState(L.t(AppLocalizationKey.locNoSkillsInstalledYet), subtitle: L.t(AppLocalizationKey.locPickSkillFromTheLibraryAboveAndTapInstall))
                    } else {
                        ForEach(filtered) { skill in
                            InstalledSkillRow(skill: skill, record: record(for: skill.id), onChanged: reloadSkills)
                        }
                    }
                }
                .onAppear(perform: reloadSkills)
            }
        }
    }

    @State private var records: [InstalledSkillRecord] = []

    /// - Input: `id`.
    /// - Output: запись навыка или nil.
    /// - What: ищет по id.
    /// - Dependencies: `records`.
    private func record(for id: String) -> InstalledSkillRecord? {
        records.first { $0.id == id }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: перечитывает навыки и реестр.
    /// - Dependencies: `AgentResourcesLoader.loadSkills`, `SkillRegistryManager.load`.
    private func reloadSkills() {
        skills = AgentResourcesLoader.loadSkills()
        records = SkillRegistryManager.load(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }
}

/// Installed skill row with full admin: version/source badges, enable/disable
/// toggle, remove (plan Раздел 3 Блок 4 п.37).
package struct InstalledSkillRow: View {
    package let skill: SkillEntry
    package let record: InstalledSkillRecord?
    package let onChanged: () -> Void

    @State private var showRemoveConfirmation = false
    @State private var mutationError: String?

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    package var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(skill.name)
                        .interfaceFont(size: 13, weight: .medium)
                        .foregroundColor(Color.mimo.textPrimary)
                    badge(skill.source)
                    if let v = record?.version { badge("v\(v)") }
                    if let r = record, !r.isEnabled { badge(L.t(AppLocalizationKey.locDisabled)) }
                }
                Text(skill.path)
                    .interfaceFont(size: 11, design: .monospaced)
                    .foregroundColor(Color.mimo.textMuted)
                    .lineLimit(1)
                if let mutationError {
                    Text(mutationError)
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.error)
                        .lineLimit(2)
                }
            }
            Spacer()
            if let r = record {
                Button(r.isEnabled ? L.t(AppLocalizationKey.locDisable) : L.t(AppLocalizationKey.locEnable)) {
                    mutationError = nil
                    do {
                        guard try SkillRegistryManager.setEnabled(
                            id: skill.id,
                            enabled: !r.isEnabled,
                            homeDirectory: home
                        ) else {
                            mutationError = "The skill registry entry is missing."
                            return
                        }
                        onChanged()
                    } catch {
                        mutationError = error.localizedDescription
                    }
                }
                .interfaceFont(size: 11)
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(r.isEnabled ? Color.mimo.textSecondary : Color.mimo.success)
            }
            Button(action: { showRemoveConfirmation = true }) {
                Image(systemName: "trash").interfaceFont(size: 12).foregroundColor(Color.mimo.error)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locDelete))
        }
        .padding(12)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .alert(L.t(AppLocalizationKey.locAlertRemoveSkill), isPresented: $showRemoveConfirmation) {
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
            Button(L.t(AppLocalizationKey.locRemove), role: .destructive) { remove() }
        } message: {
            Text(L.t(AppLocalizationKey.locAlertDeleteSkillMessage)
                .replacingOccurrences(of: "{0}", with: skill.name)
                .replacingOccurrences(of: "{1}", with: MyCoderPaths.skillsDir(homeDirectory: home).path))
        }
    }

    /// - Input: `text`.
    /// - Output: маленький бейдж.
    /// - What: компактная подпись с фоном.
    /// - Dependencies: `interfaceFont`, `Color.mimo`.
    private func badge(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: 9, weight: .medium)
            .foregroundColor(Color.mimo.textMuted)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.mimo.backgroundAlt.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: удаляет каталог навыка и запись реестра, показывая ошибку при сбое.
    /// - Dependencies: `MyCoderPaths.skillDir`, `FileManager`, `mutationError`.
    private func remove() {
        mutationError = nil
        do {
            let dir = MyCoderPaths.skillDir(id: skill.id, homeDirectory: home)
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir)
            }
            guard try SkillRegistryManager.remove(id: skill.id, homeDirectory: home) else {
                mutationError = "The skill registry entry is missing."
                return
            }
            onChanged()
        } catch {
            mutationError = error.localizedDescription
        }
    }
}
