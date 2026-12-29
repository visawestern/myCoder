import Foundation

/// One read per settings refresh. Filtering and row construction only use memory.
package struct MCPSettingsSnapshot {
    package let servers: [MCPServerEntry]
    package let installed: Set<String>
    package let records: [String: InstalledMCPRecord]

    /// - Input: Settings home directory.
    /// - Output: Installed servers and registry data for the list and library.
    /// - What: Read both files on the generic executor, outside the view's main actor.
    /// - Dependencies: AgentResourcesLoader, MCPRegistryManager.
    nonisolated package static func load(home: URL) async -> Self? {
        guard !Task.isCancelled else { return nil }
        let servers = AgentResourcesLoader.loadMCPServers(homeDirectory: home)
        guard !Task.isCancelled else { return nil }
        let records = MCPRegistryManager.load(homeDirectory: home)
        return Self(servers: servers, installed: Set(servers.map(\.id)),
                    records: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }))
    }

    /// - Input: A library card.
    /// - Output: Whether an installed version differs from a declared version.
    /// - What: Match the registry's update policy without repeating file I/O.
    /// - Dependencies: CatalogMCPServerItem, InstalledMCPRecord.
    package func updateAvailable(for server: CatalogMCPServerItem) -> Bool {
        guard let version = server.version, !version.isEmpty, let record = records[server.id] else { return false }
        return record.version != version
    }

    /// - Input: None.
    /// - Output: Decoded catalog or its loading error.
    /// - What: Keep bundle reads and JSON decoding off the main actor.
    /// - Dependencies: AgentResourceCatalog.
    nonisolated package static func catalog() async throws -> AgentResourceCatalogDocument {
        try Task.checkCancellation()
        return try AgentResourceCatalog.loadBundled()
    }

    /// - Input: All catalog requirements and a resolver.
    /// - Output: One result per distinct requirement.
    /// - What: Run blocking binary and version probes off the main actor, independently of search.
    /// - Dependencies: AgentDependencyResolver.
    nonisolated package static func checks(
        _ requirements: [String],
        resolve: (String) -> AgentDependencyResolver.CheckResult
    ) async throws -> [String: AgentDependencyResolver.CheckResult] {
        var results: [String: AgentDependencyResolver.CheckResult] = [:]
        for requirement in requirements where results[requirement] == nil {
            try Task.checkCancellation()
            results[requirement] = resolve(requirement)
        }
        try Task.checkCancellation()
        return results
    }
}

/// A window owns one dependency batch independently of disposable Settings tabs.
@MainActor
package final class MCPSettingsDependencySession {
    package typealias Results = [String: AgentDependencyResolver.CheckResult]
    private struct Run {
        let id = UUID()
        let home: URL
        let requirements: Set<String>
        let task: Task<Results?, Never>
    }
    private var run: Run?

    package init() {}

    deinit { run?.task.cancel() }

    /// - Input: an explicitly pressed refresh control.
    /// - Output: no previous batch remains eligible for presentation.
    /// - What: the next ordinary local dependency read starts a fresh batch.
    /// - Dependencies: existing window-owned task and cancellation.
    package func invalidate() {
        run?.task.cancel()
        run = nil
    }

    /// - Input: Home, all catalog requirements and an off-main batch resolver.
    /// - Output: Checks only for a current, non-cancelled caller.
    /// - What: Coalesce probes in flight and reuse results across tab remounts.
    /// - Dependencies: Window-owned run, detached task, caller cancellation.
    package func results(
        home: URL, requirements: [String],
        resolve: @escaping @Sendable ([String]) async throws -> Results
    ) async -> Results? {
        guard !Task.isCancelled else { return nil }
        let keys = Set(requirements)
        let current: Run
        if let run, run.home == home, run.requirements == keys {
            current = run
        } else {
            run?.task.cancel()
            let distinct = requirements.reduce(into: [String]()) { list, item in
                if !list.contains(item) { list.append(item) }
            }
            let task = Task<Results?, Never>.detached(priority: .utility) {
                do { return try await resolve(distinct) }
                catch { return nil } // Cancelled/failed probes provide no availability claims.
            }
            current = Run(home: home, requirements: keys, task: task)
            run = current
        }
        let value = await current.task.value
        guard !Task.isCancelled, run?.id == current.id else { return nil }
        if value == nil { run = nil }
        return value
    }
}
