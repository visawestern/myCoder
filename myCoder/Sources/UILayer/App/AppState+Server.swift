import Foundation
import SwiftUI
import AppKit

/// Подключение к локальному серверу и его каталоги.
extension AppState {
    /// - Input: none.
    /// - Output: none.
    /// - What: runs the former ContentView startup operations with unchanged
    ///   opt-in guards and ordering. The process coordinates overlapping mounts.
    /// - Dependencies: AppLaunchCoordinator, provider and server load methods.
    package func loadWorkspaceInitialContent() async {
        await AppLaunchCoordinator.runWorkspaceContentLoad(
            loadProviders: { self.loadCustomProviders() },
            connect: { await self.connectToServer() },
            loadSessions: { await self.loadSessionsFromServer() },
            loadModels: { await self.loadOptedInStartupModelsFromServer() }
        )
    }

    /// The server connection is opt-in: the app never connects to a local
    /// agent on its own, because that agent's provider catalog would show up
    /// as providers the user never added.
    /// - Input: `defaults` — UserDefaults
    /// - Output: Bool
    /// - What: The server connection is opt-in: the app never connects to a local agent on its own, because that agent's provider catalog would show up as providers the user never added.
    /// - Dependencies: `UserDefaults`
    package static func serverConnectionEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: "com.mycoder.serverConnectionEnabled")
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: при включённом соединении пробует подключиться к серверу, иначе остаётся offline.
    /// - Dependencies: `serverConnectionEnabled`, `serverConnectionManager`, `syncAccessLevelFromServer`.
    package func connectToServer() async {
        // The startup probe runs only for an explicitly enabled connection.
        // Without it the app stays offline until the user connects from the
        // Remote connection sheet — no foreign provider catalog appears.
        let ownerDefaults = defaults
        guard Self.serverConnectionEnabled(defaults: ownerDefaults) else {
            serverConnected = false
            return
        }
        let client = mimoClient
        let manager = serverConnectionManager
        let ownsProbe = {
            self.mimoClient === client && self.serverConnectionManager === manager && self.defaults === ownerDefaults
        }
        // Complete the health check before deciding whether server-backed
        // models may load. Never publish a completed probe for a new owner.
        await manager?.checkAvailability()
        guard ownsProbe() else { return }
        // The user can disconnect while health is in flight. A late healthy
        // reply must not restore readiness or start the config read.
        guard Self.serverConnectionEnabled(defaults: ownerDefaults) else {
            serverConnected = false
            return
        }
        let managerConnected = manager?.isConnected == true
        serverConnected = ServerConnectionReadinessLogic.appStateConnectionState(
            isConnected: serverConnected,
            healthHealthy: managerConnected
        )
        if serverConnected, ownsProbe(), Self.serverConnectionEnabled(defaults: ownerDefaults) {
            await syncAccessLevelFromServer()
        }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: starts the scene's model refresh only while the server is both opted in and ready.
    /// - Dependencies: serverConnectionEnabled, loadModelsFromServer.
    package func loadOptedInStartupModelsFromServer() async {
        guard Self.serverConnectionEnabled(defaults: defaults), serverConnected else { return }
        await loadModelsFromServer()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: грузит проекты и сессии из локальной БД, затем при необходимости с сервера.
    /// - Dependencies: `loadProjectsFromDatabase`, `databaseBridge`, `mimoClient`.
    package func loadSessionsFromServer() async {
        // Sessions come from the local DB, then optionally from a server the
        // user is already running on localhost. We NEVER spawn a `mimo` CLI or
        // launch `mimo serve` ourselves — the app is fully decoupled from MiMo.
        // 1. Load from the local database.
        await loadProjectsFromDatabase()

        // 2. A previously healthy manager alone is not permission to
        // sync. Keep the local refresh and tab cleanup even when opted out.
        if Self.serverConnectionEnabled(defaults: defaults),
           serverConnectionManager?.isConnected == true {
            let adapter = ServerToLocalMigrationAdapter(client: mimoClient)
            if let workspace = selectedWorkspace {
                let syncedSessions = await adapter.loadSessions(projectId: workspace.id)
                await MainActor.run {
                    if !syncedSessions.isEmpty {
                        // Audit 2026-09-09: never wipe standalone chats on
                        // server sync (same loss as the project-DB load).
                        // Sourced from the database — the in-memory list may
                        // be mid-reload when the sync lands.
                        let storedStandalone = databaseBridge.loadStandaloneSessions()
                        let standalone = storedStandalone.filter { stored in
                            !syncedSessions.contains(where: { synced in synced.id == stored.id })
                        }
                        self.sessions = syncedSessions + standalone
                    }
                }
            }
        }
        // Чаты загружены: вкладки чатов, удалённых до перезапуска или в
        // другом окне, вычищаются сразу при входе, а не при клике по ним.
        await MainActor.run {
            self.pruneDeletedChatTabs()
            self.pruneRecentlyClosedTabs()
            self.refreshUnfinishedWizards()
        }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: publishes a catalogue only to the window and client that requested it.
    /// - Dependencies: mimoClient.providers, serverConnectionEnabled, ServerProviderCatalogStore.
    package func loadModelsFromServer() async {
        let client = mimoClient
        let ownerDefaults = defaults
        let wasOptedIn = Self.serverConnectionEnabled(defaults: ownerDefaults)
        // An address can be re-used with a new client. A stopped connection
        // keeps its client object, so don't revive an opted-in catalogue after Stop.
        let ownsCatalogue = {
            self.mimoClient === client && self.defaults === ownerDefaults
                && (!wasOptedIn || Self.serverConnectionEnabled(defaults: ownerDefaults))
        }
        do {
            let providers = try await client.providers()
            guard ownsCatalogue() else { return }
            serverProviders = providers
            guard ownsCatalogue() else { return }
            ServerProviderCatalogStore.save(providers, defaults: ownerDefaults)
            guard ownsCatalogue() else { return }
            validateAndReconcileSelections()
        } catch {
            AppLog.append("Failed to load models: \(error)")
        }
    }
}
