import SwiftUI

package enum AgentResourceLibraryMode {
    case skills
    case mcpServers
}

package struct AgentResourceLibraryView: View {
    package let mode: AgentResourceLibraryMode
    package let searchQuery: String
    package var onInstalled: () -> Void
    package var mcpSnapshot: MCPSettingsSnapshot? = nil
    package var mcpDependencies: MCPSettingsDependencySession? = nil
    package var mcpFixture: MCPSettingsFixture? = nil

    @State private var checks: [String: AgentDependencyResolver.CheckResult] = [:]

    @State private var catalog: AgentResourceCatalogDocument?
    @State private var installingIDs: Set<String> = []
    @State private var installErrors: [String: String] = [:]
    @State private var installNotes: [String: String] = [:]
    @State private var loadError: String?
    @State private var installedRevision = 0
    @State private var uninstallCandidate: LibraryItem?

    private let installer = AgentResourceInstaller()
    private var palette: SkillCatalogReferencePalette { mcpFixture?.palette ?? .current }
    private var warningColor: Color { mcpFixture == nil ? Color.mimo.warning : .orange }
    private var errorColor: Color { mcpFixture == nil ? Color.mimo.error : .red }
    private var subtleColor: Color { mcpFixture == nil ? Color.mimo.subtleFill : .gray.opacity(0.15) }

    /// - Input: a catalog or control localization key.
    /// - Output: the actual runtime language or the fixture's explicit language.
    /// - What: preserve every production label without reading fixture-external preferences.
    /// - Dependencies: localization and immutable fixture language.
    private func localized(_ key: AppLocalizationKey) -> String {
        if let mcpFixture { return AppLocalization.string(key, language: mcpFixture.language) }
        return L.t(key)
    }

    /// - Input: an existing English catalog status with a registered translation.
    /// - Output: the current locale or the fixture's explicitly supplied language.
    /// - What: keeps the empty-result status local without changing any catalog data.
    /// - Dependencies: existing runtime and explicit-language localization.
    private func localized(_ english: String) -> String {
        if let mcpFixture { return AppLocalization.string(forEnglish: english, language: mcpFixture.language) }
        return L.t(english)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localized(AppLocalizationKey.locLibrary))
                .interfaceFont(size: 12, weight: .semibold)
                .foregroundColor(palette.textMuted)

            if let loadError {
                libraryMessage(loadError, tone: .warning)
            } else if catalog == nil {
                let progress = ProgressView().controlSize(.small)
                if let mcpFixture {
                    mcpFixture.observed(progress, stage: .catalogLoading)
                } else { progress }
            } else {
                let items = visibleItems
                if items.isEmpty {
                    libraryMessage(localized("No library items match your search."), tone: .muted)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(items, id: \.id) { item in
                            if let mcpFixture {
                                mcpFixture.observed(libraryCard(item), stage: .card(item.id))
                            } else { libraryCard(item) }
                        }
                    }
                }
            }
        }
        .task(id: mode) { await loadCatalog() }
        .alert(item: $uninstallCandidate) { item in
            Alert(
                title: Text(SkillUninstallPolicy.confirmationTitle(for: item.name)),
                message: Text(SkillUninstallPolicy.confirmationMessage(for: item.name)),
                primaryButton: .destructive(Text(localized(AppLocalizationKey.locUninstall))) {
                    Task { await uninstall(item) }
                },
                secondaryButton: .cancel(Text(localized(AppLocalizationKey.locCancel)))
            )
        }
    }

    private var visibleItems: [LibraryItem] {
        _ = installedRevision
        guard let catalog else { return [] }
        switch mode {
        case .skills:
            let home = FileManager.default.homeDirectoryForCurrentUser
            return AgentResourceLibraryLogic.filterSkills(catalog.skills, query: searchQuery).map { skill in
                LibraryItem(
                    id: skill.id,
                    name: skill.name,
                    description: skill.description,
                    category: skill.category,
                    isInstalled: AgentResourceLibraryLogic.isSkillInstalled(id: skill.id, homeDirectory: home),
                    updateAvailable: SkillRegistryManager.updateAvailable(
                        for: skill.id,
                        catalogVersion: skill.version ?? "",
                        homeDirectory: home
                    ),
                    relatedHint: dependencyHint(
                        for: AgentDependencyResolver.resolve(skill: skill, homeDirectory: home),
                        mcpHint: skill.relatedMCPIDs.isEmpty
                            ? nil
                            : "MCP: \(skill.relatedMCPIDs.joined(separator: ", "))"
                    )
                )
            }
        case .mcpServers:
            return AgentResourceLibraryLogic.filterMCPServers(catalog.mcpServers, query: searchQuery).map { server in
                LibraryItem(
                    id: server.id,
                    name: server.name,
                    description: server.description,
                    category: server.category,
                    isInstalled: mcpSnapshot?.installed.contains(server.id) ?? false,
                    updateAvailable: mcpSnapshot?.updateAvailable(for: server) ?? false,
                    relatedHint: dependencyHint(for: server.requirementIDs.compactMap { checks[$0] }, mcpHint: nil)
                )
            }
        }
    }

    /// Human-readable dependency line (plan Section 4 п.17): "Requires node ≥18;
    /// playwright-mcp not installed" or nil when no declared dependencies exist.
    /// - Input: `results` — [AgentDependencyResolver.CheckResult], `mcpHint` — String?
    /// - Output: String?
    /// - What: Human-readable dependency line (plan Section 4 п.17): "Requires node ≥18; playwright-mcp not installed" or nil when no declared dependencies exist.
    /// - Dependencies: `AgentDependencyResolver`, `CheckResult`, `AppLocalizationKey.locRequires`, `AppLocalizationKey.locDependenciesSatisfied`, `AppLocalizationKey.locDependenciesMissing`
    private func dependencyHint(for results: [AgentDependencyResolver.CheckResult], mcpHint: String?) -> String? {
        guard !results.isEmpty else { return mcpHint }
        let missing = results.filter { !$0.isSatisfied }
        let parts = results.map(\.detail)
        var line = "\(localized(AppLocalizationKey.locRequires)): \(parts.joined(separator: "; "))"
        if let mcpHint = mcpHint {
            line += " · \(mcpHint)"
        }
        line += missing.isEmpty
            ? " · \(localized(AppLocalizationKey.locDependenciesSatisfied))"
            : " · \(localized(AppLocalizationKey.locDependenciesMissing))"
        return line
    }

    @ViewBuilder
    /// - Input: `item`.
    /// - Output: карточка ресурса.
    /// - What: имя, описание и кнопка установки.
    /// - Dependencies: `LibraryItem`, `installButton`.
    private func libraryCard(_ item: LibraryItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .interfaceFont(size: 13, weight: .semibold)
                        .foregroundColor(palette.textPrimary)
                    Text(item.category)
                        .interfaceFont(size: 10, weight: .medium)
                        .foregroundColor(palette.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(subtleColor)
                        .clipShape(Capsule())
                    if item.updateAvailable {
                        Text(localized(AppLocalizationKey.locUpdateAvailable))
                            .interfaceFont(size: 10, weight: .semibold)
                            .foregroundColor(warningColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(warningColor.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }
                Text(item.description)
                    .interfaceFont(size: 12)
                    .foregroundColor(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let relatedHint = item.relatedHint {
                    let hint = Text(relatedHint)
                        .interfaceFont(size: 11)
                        .foregroundColor(palette.textMuted)
                    if let mcpFixture {
                        mcpFixture.observed(hint, stage: .dependency(item.id))
                    } else { hint }
                }
                if let note = installNotes[item.id] {
                    Text("\(localized(AppLocalizationKey.locNote)): \(note)")
                        .interfaceFont(size: 11)
                        .foregroundColor(palette.textMuted)
                }
                if let error = installErrors[item.id] {
                    Text(error)
                        .interfaceFont(size: 11)
                        .foregroundColor(errorColor)
                }
            }
            Spacer(minLength: 8)
            installButton(for: item).disabled(mcpFixture != nil)
        }
        .padding(12)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    /// - Input: `item`.
    /// - Output: кнопка установки/удаления или прогресс.
    /// - What: зависит от isInstalled и installingIDs.
    /// - Dependencies: `install`, `uninstall`.
    private func installButton(for item: LibraryItem) -> some View {
        if item.isInstalled {
            if installingIDs.contains(item.id) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 72)
            } else if item.updateAvailable {
                Button(localized(AppLocalizationKey.locUpdate)) {
                    Task { await update(item) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(warningColor)
            } else {
                Button(localized(AppLocalizationKey.locUninstall)) {
                    uninstallCandidate = item
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(errorColor)
            }
        } else if installingIDs.contains(item.id) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 72)
        } else {
            Button(localized(AppLocalizationKey.locInstall)) {
                Task { await install(item) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    /// - Input: текст и тон.
    /// - Output: строка сообщения с цветом.
    /// - What: рисует текст в цвете тона.
    /// - Dependencies: `LibraryMessageTone`.
    private func libraryMessage(_ text: String, tone: LibraryMessageTone) -> some View {
        Text(text)
            .interfaceFont(size: 12)
            .foregroundColor(mcpFixture == nil ? tone.color : palette.textMuted)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: грузит встроенный каталог и запоминает ошибку.
    /// - Dependencies: `MCPSettingsSnapshot`, `AgentDependencyResolver`.
    private func loadCatalog() async {
        do {
            let document: AgentResourceCatalogDocument
            if let mcpFixture { document = try await mcpFixture.loadCatalog() }
            else { document = try await MCPSettingsSnapshot.catalog() }
            guard !Task.isCancelled else { return }
            catalog = document
            loadError = nil
            guard mode == .mcpServers, let mcpDependencies else { return }
            // Publish cards first. The window owns checks, not the tab or search.
            let required = document.mcpServers.flatMap(\.requirementIDs)
            let results: MCPSettingsDependencySession.Results?
            if let mcpFixture {
                results = await mcpDependencies.results(home: mcpFixture.home, requirements: required,
                                                        resolve: mcpFixture.resolve)
            } else {
                let home = FileManager.default.homeDirectoryForCurrentUser
                results = await mcpDependencies.results(home: home, requirements: required) { requirements in
                    try await MCPSettingsSnapshot.checks(requirements) {
                        AgentDependencyResolver.resolve(requirement: $0, homeDirectory: home)
                    }
                }
            }
            guard !Task.isCancelled, let results else { return }
            checks = results
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    @MainActor
    /// - Input: `item`.
    /// - Output: нет.
    /// - What: ставит ресурс с маркерами и собирает ошибку/примечание.
    /// - Dependencies: `catalog`, `installingIDs`, `installErrors`, `installNotes`.
    private func install(_ item: LibraryItem) async {
        guard mcpFixture == nil, let catalog else { return }
        installingIDs.insert(item.id)
        installErrors[item.id] = nil
        installNotes[item.id] = nil
        defer { installingIDs.remove(item.id) }

        do {
            switch mode {
            case .skills:
                guard let skill = catalog.skills.first(where: { $0.id == item.id }) else { return }
                let unresolved = try await installer.installSkillWithDependencies(
                    skill,
                    catalog: catalog,
                    homeDirectory: FileManager.default.homeDirectoryForCurrentUser
                )
                if !unresolved.isEmpty {
                    installNotes[item.id] = unresolved.joined(separator: ", ")
                }
            case .mcpServers:
                guard let server = catalog.mcpServers.first(where: { $0.id == item.id }) else { return }
                try await installer.installMCPServer(server, homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            }
            onInstalled()
            installedRevision += 1
        } catch {
            installErrors[item.id] = error.localizedDescription
        }
    }

    @MainActor
    /// - Input: `item`.
    /// - Output: нет.
    /// - What: ставит маркер установки, ставит ресурс и собирает ошибку.
    /// - Dependencies: `catalog`, `installingIDs`, `installErrors`, `AgentResourceInstaller`.
    private func update(_ item: LibraryItem) async {
        guard mcpFixture == nil, let catalog else { return }
        installingIDs.insert(item.id)
        installErrors[item.id] = nil
        defer { installingIDs.remove(item.id) }

        do {
            switch mode {
            case .skills:
                guard let skill = catalog.skills.first(where: { $0.id == item.id }) else { return }
                try installer.updateSkill(skill, homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            case .mcpServers:
                guard let server = catalog.mcpServers.first(where: { $0.id == item.id }) else { return }
                try await installer.updateMCPServer(server, homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            }
            onInstalled()
            installedRevision += 1
        } catch {
            installErrors[item.id] = error.localizedDescription
        }
    }

    @MainActor
    /// - Input: `item`.
    /// - Output: нет.
    /// - What: ставит маркер, удаляет ресурс и собирает ошибку.
    /// - Dependencies: `catalog`, `installingIDs`, `installErrors`, `AgentResourceInstaller`.
    private func uninstall(_ item: LibraryItem) async {
        guard mcpFixture == nil, let catalog else { return }
        installingIDs.insert(item.id)
        installErrors[item.id] = nil
        defer { installingIDs.remove(item.id) }

        do {
            switch mode {
            case .skills:
                guard let skill = catalog.skills.first(where: { $0.id == item.id }) else { return }
                try installer.uninstallSkill(skill, homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            case .mcpServers:
                guard let server = catalog.mcpServers.first(where: { $0.id == item.id }) else { return }
                try installer.uninstallMCPServer(server, homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            }
            onInstalled()
            installedRevision += 1
        } catch {
            installErrors[item.id] = error.localizedDescription
        }
    }
}

private struct LibraryItem: Identifiable {
    package let id: String
    package let name: String
    package let description: String
    package let category: String
    package let isInstalled: Bool
    package let updateAvailable: Bool
    package let relatedHint: String?
}

private enum LibraryMessageTone {
    case muted
    case warning

    package var color: Color {
        switch self {
        case .muted: return Color.mimo.textMuted
        case .warning: return Color.mimo.warning
        }
    }
}
