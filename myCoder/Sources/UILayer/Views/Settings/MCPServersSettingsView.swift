import SwiftUI

/// Session-scoped health check cache + concurrency limiter.
/// Prevents N parallel probes on every tab appear and caches results per session.
@MainActor
package final class MCPHealthSession {
    private var cache: [String: MCPHealthStatus] = [:]
    private var inFlight: Set<String> = []
    private let maxConcurrent = 3
    package let dependencies = MCPSettingsDependencySession()

    package init() {}

    /// - Input: `id`.
    /// - Output: закэшированный статус или nil.
    /// - What: читает cache.
    /// - Dependencies: `cache`.
    package func cachedStatus(for id: String) -> MCPHealthStatus? { cache[id] }

    /// - Input: `id`.
    /// - Output: true, если проверка ещё идёт.
    /// - What: проверяет inFlight.
    /// - Dependencies: `inFlight`.
    package func isChecking(_ id: String) -> Bool { inFlight.contains(id) }

    /// - Input: id и статус.
    /// - Output: нет.
    /// - What: кэширует статус, снимает in-flight.
    /// - Dependencies: `cache`, `inFlight`.
    package func update(_ id: String, _ status: MCPHealthStatus) {
        cache[id] = status
        inFlight.remove(id)
    }

    /// - Input: ID проверяемого сервера.
    /// - Output: нет.
    /// - What: освобождает слот отменённой проверки без записи ошибки в кэш.
    /// - Dependencies: `inFlight`.
    package func cancelCheck(_ id: String) {
        inFlight.remove(id)
    }

    /// - Input: `id`.
    /// - Output: true, если проверку можно начать.
    /// - What: не дублирует in-flight и уважает maxConcurrent.
    /// - Dependencies: `inFlight`, `maxConcurrent`.
    package func beginCheck(_ id: String) -> Bool {
        guard !inFlight.contains(id), inFlight.count < maxConcurrent else { return false }
        inFlight.insert(id)
        return true
    }
}

package struct MCPServersSettingsView: View {
    @EnvironmentObject package var appState: AppState
    @State private var searchQuery = ""
    @State private var snapshot: MCPSettingsSnapshot?
    @State private var revision = 0
    @State private var dependencyRevision = UUID()
    private let fixture: MCPSettingsFixture?

    package init() { fixture = nil }
    init(fixture: MCPSettingsFixture) { self.fixture = fixture }

    private var dependencies: MCPSettingsDependencySession {
        fixture?.session ?? appState.uiServices.mcpHealth.dependencies
    }

    private var palette: SkillCatalogReferencePalette { fixture?.palette ?? .current }

    /// - Input: one settings localization key.
    /// - Output: actual current language or the fixture's explicit language.
    /// - What: no global appearance or preference lookup from the isolated fixture.
    /// - Dependencies: existing localization keys and immutable fixture language.
    private func localized(_ key: AppLocalizationKey) -> String {
        if let fixture { return AppLocalization.string(key, language: fixture.language) }
        return L.t(key)
    }

    package var body: some View {
        if let fixture { fixture.observed(content, stage: .shell) } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(localized(AppLocalizationKey.locMcpServers))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(palette.textPrimary)

            Text(localized(AppLocalizationKey.locBrowseTheLibraryAndInstallMcpServersOneClickCon))
                .interfaceFont(size: 14)
                .foregroundColor(palette.textSecondary)

            if fixture == nil && !appState.supportsToolcallForSelection {
                Text(localized(AppLocalizationKey.locToolsUnavailableForTheCurrentModelProvider))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.warning)
            }

            HStack {
                let field = TextField(localized(AppLocalizationKey.locSearchMCPServers), text: $searchQuery)
                if let fixture {
                    fixture.observed(field.textFieldStyle(.roundedBorder), stage: .search)
                        .onAppear { fixture.query($searchQuery) }
                } else { field.zcodeTextFieldStyle() }
                refreshControl
            }

            // Сначала уже добавленные серверы (как LSP/плагины/команды),
            // затем библиотека для добавления новых (директива 2026-12-01).
            if let snapshot {
                let filtered = AgentResourcesLoader.filterEntries(snapshot.servers, query: searchQuery) { $0.name }
                Text("\(localized(AppLocalizationKey.locConfigured)) \(filtered.count)")
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(palette.textMuted)

                if filtered.isEmpty {
                    let title = localized(.locNoMCPServersConfigured)
                    let subtitle = localized(.locPickServerFromTheLibraryAboveAndTapInstall)
                    if fixture != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: title).interfaceFont(size: 14).foregroundColor(palette.textMuted)
                            Text(verbatim: subtitle).interfaceFont(size: 12).foregroundColor(palette.textSecondary)
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface)
                    } else { settingsEmptyState(title, subtitle: subtitle) }
                } else if fixture == nil {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(filtered) { server in
                            InstalledMCPRow(server: server, onChanged: reloadServers,
                                            healthSession: appState.uiServices.mcpHealth,
                                            registryStatus: snapshot.records[server.id])
                        }
                    }
                }

                AgentResourceLibraryView(
                    mode: .mcpServers,
                    searchQuery: searchQuery,
                    onInstalled: reloadServers,
                    mcpSnapshot: snapshot,
                    mcpDependencies: dependencies,
                    mcpFixture: fixture
                )
                .id(dependencyRevision)
            } else {
                let progress = ProgressView().controlSize(.small)
                if let fixture { fixture.observed(progress, stage: .snapshotLoading) } else { progress }
            }
        }
        .task(id: revision) { [revision] in
            let result: MCPSettingsSnapshot?
            if let fixture { result = await fixture.loadSnapshot() }
            else { result = await MCPSettingsSnapshot.load(home: FileManager.default.homeDirectoryForCurrentUser) }
            guard !Task.isCancelled, self.revision == revision else { return }
            snapshot = result
        }
    }

    private var refreshControl: some View {
        let button = Button(localized(.locRefreshCatalog)) { refreshCatalog() }.controlSize(.small)
        return Group {
            if let fixture {
                button.buttonStyle(MCPFixtureRefreshStyle(capture: fixture.refresh))
            } else { button }
        }
    }

    /// - Input: an explicit press of the refresh button.
    /// - Output: new local snapshot and existing dependency check batch.
    /// - What: search or tab remount do not invalidate checks; explicit refresh does.
    /// - Dependencies: window-owned dependency session and ordinary view reload.
    private func refreshCatalog() {
        dependencies.invalidate()
        dependencyRevision = UUID()
        // Keep installed rows mounted; their existing health operations are not restarted.
        reloadServers()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отменяет устаревшую загрузку и запрашивает новые данные.
    /// - Dependencies: `revision`.
    private func reloadServers() {
        revision += 1
    }
}

/// Installed MCP row with full admin: health dot, enable/disable (writes the
/// `disabled` flag to mcp.json), remove (plan Раздел 4 Блок 4 п.37). The dot
/// reflects the *real* health probe (E11): green = alive, red = failing,
/// gray = disabled / not yet checked — never the enabled preference alone.
package struct InstalledMCPRow: View {
    package let server: MCPServerEntry
    package let onChanged: () -> Void
    /// Кэш проверок окна (`AppUIServices.mcpHealth`).
    package let healthSession: MCPHealthSession
    package var registryStatus: InstalledMCPRecord? = nil

    @State private var showRemoveConfirmation = false
    @State private var healthStatus: MCPHealthStatus = .unknown
    @State private var mutationError: String?

    private var configURL: URL {
        MyCoderPaths.mcpConfigURL(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }
    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private var healthColor: Color {
        switch healthStatus {
        case .healthy: return Color.mimo.success
        case .unhealthy: return Color.mimo.error
        case .unknown: return Color.mimo.textMuted
        }
    }

    package var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(healthColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(server.name)
                    .interfaceFont(size: 13, weight: .medium)
                    .foregroundColor(Color.mimo.textPrimary)
                if let command = server.command {
                    Text(command)
                        .interfaceFont(size: 11, design: .monospaced)
                        .foregroundColor(Color.mimo.textMuted)
                        .lineLimit(1)
                }
                if let mutationError {
                    Text(mutationError)
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.error)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button(server.isEnabled ? L.t(AppLocalizationKey.locDisable) : L.t(AppLocalizationKey.locEnable)) {
                setDisabled(!server.isEnabled)
            }
            .interfaceFont(size: 11)
            .buttonStyle(HandCursorButtonStyle())
            .foregroundColor(server.isEnabled ? Color.mimo.textSecondary : Color.mimo.success)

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
        .alert(L.t(AppLocalizationKey.locAlertRemoveMCPServer), isPresented: $showRemoveConfirmation) {
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
            Button(L.t(AppLocalizationKey.locRemove), role: .destructive) { remove() }
        } message: {
            Text(L.t(AppLocalizationKey.locAlertDeleteMCPMessage).replacingOccurrences(of: "{0}", with: server.name).replacingOccurrences(of: "{1}", with: configURL.path))
        }
        .task(id: server) {
            await refreshHealth()
        }
    }

    /// Runs a real health probe (HTTP GET or stdio PATH resolution) with
    /// session caching and concurrency limiting. Skips if already cached this
    /// session or if max concurrent checks are running.
    /// - Input: нет
    /// - Output: нет
    /// - What: Runs a real health probe (HTTP GET or stdio PATH resolution) with session caching and concurrency limiting. Skips if already cached this session or if max concurrent checks are running.
    /// - Dependencies: `healthSession`, `registryStatus`, `MCPHealthCheckLogic.status`, `MCPHealthChecker`, `MCPHealthStatus`
    private func refreshHealth() async {
        healthStatus = .unknown
        guard server.isEnabled, !Task.isCancelled else { return }
        let session = healthSession

        // 1) Use session cache to avoid re-probe on tab switch.
        if let cached = session.cachedStatus(for: server.id) {
            healthStatus = cached
            return
        }

        // 2) Fall back to registry if recent (<5 min).
        let mapped = MCPHealthCheckLogic.status(
            isEnabled: server.isEnabled,
            lastCheck: registryStatus?.lastHealthCheck,
            lastStatus: registryStatus?.lastHealthStatus
        )
        if mapped != .unknown {
            healthStatus = mapped
            session.update(server.id, mapped)
            return
        }

        // 3) Throttle concurrent probes (max 3).
        guard session.beginCheck(server.id) else {
            healthStatus = .unknown
            return
        }

        let checker = MCPHealthChecker()
        do {
            let fresh = try await checker.check(server, homeDirectory: home)
            try Task.checkCancellation()
            healthStatus = fresh.map { $0 ? MCPHealthStatus.healthy : .unhealthy } ?? .unknown
            session.update(server.id, healthStatus)
        } catch {
            session.cancelCheck(server.id)
        }
    }

    /// - Input: `disabled`.
    /// - Output: нет.
    /// - What: мутирует mcp.json (setDisabled) и перезагружает список, ошибку показывает.
    /// - Dependencies: `MCPConfigMutationLogic.setDisabled`, `configURL`, `server`.
    private func setDisabled(_ disabled: Bool) {
        mutationError = nil
        do {
            let data = try Data(contentsOf: configURL)
            let output = try MCPConfigMutationLogic.setDisabled(data: data, id: server.id, disabled: disabled)
            let originalData = data
            do {
                try output.write(to: configURL, options: .atomic)
                guard try MCPRegistryManager.setEnabled(id: server.id, enabled: !disabled, homeDirectory: home) else {
                    throw MCPConfigMutationError.targetMissing(server.id)
                }
            } catch {
                try? originalData.write(to: configURL, options: .atomic)
                throw error
            }
            onChanged()
        } catch {
            mutationError = error.localizedDescription
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: удаляет сервер из mcp.json и перезагружает список, ошибку показывает.
    /// - Dependencies: `MCPConfigMutationLogic.remove`, `configURL`, `server`.
    private func remove() {
        mutationError = nil
        do {
            let data = try Data(contentsOf: configURL)
            let output = try MCPConfigMutationLogic.remove(data: data, id: server.id)
            let originalData = data
            do {
                try output.write(to: configURL, options: .atomic)
                guard try MCPRegistryManager.remove(id: server.id, homeDirectory: home) else {
                    throw MCPConfigMutationError.targetMissing(server.id)
                }
            } catch {
                try? originalData.write(to: configURL, options: .atomic)
                throw error
            }
            onChanged()
        } catch {
            mutationError = error.localizedDescription
        }
    }
}
