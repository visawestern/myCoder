import Foundation
import SwiftUI
import AppKit

/// Режим встроенного сервера.
extension AppState {
    /// - Input: нет.
    /// - Output: нет.
    /// - What: декодирует кастомных провайдеров из defaults, сохраняя исходные байты при потере записей.
    /// - Dependencies: `defaults`, `CustomProvider.decodeList`.
    package func loadCustomProviders() {
        if let data = defaults.data(forKey: "com.mycoder.customProviders") {
            let decoded = CustomProvider.decodeList(data)
            if decoded == nil || (decoded?.dropped ?? 0) > 0 {
                // Keep the original bytes: the next save writes only the
                // readable providers (audit 2026-12-11, F56).
                defaults.set(data, forKey: "com.mycoder.customProviders.unreadable")
            }
            customProviders = decoded?.providers ?? []
            // Restore apiKey from UserDefaults for any provider that has been migrated
            for i in customProviders.indices {
                if customProviders[i].type.supportsDirectAPI && customProviders[i].apiKey.isEmpty {
                    if let apiKeyStoreKey = databaseBridge.getProviderAPIKey(providerId: customProviders[i].id) {
                        customProviders[i].apiKey = apiKeyStoreKey
                    }
                }
            }
            let deduplicated = ProviderDuplicationLogic.removingDuplicates(customProviders.filter { $0.type.supportsDirectAPI })
                + customProviders.filter { !$0.type.supportsDirectAPI }
            if deduplicated.count != customProviders.count {
                for removed in customProviders where !deduplicated.contains(where: { $0.id == removed.id }) {
                    databaseBridge.deleteProviderAPIKey(providerId: removed.id)
                }
                customProviders = deduplicated
                saveCustomProviders()
            }
        }
        for provider in customProviders where provider.type.supportsDirectAPI && provider.isEnabled {
            loadModelsFromCustomProvider(provider)
        }
        validateAndReconcileSelections()
    }

    /// - Input: хост и порт.
    /// - Output: нет.
    /// - What: создаёт клиент и сохраняет host/port в состоянии на main actor.
    /// - Dependencies: connectToServeUsingSession.
    package func connectToServe(hostname: String, port: Int) async {
        await connectToServeUsingSession(hostname: hostname, port: port, session: nil)
    }

    /// - Input: хост, порт и необязательный транспорт для изолированных проверок.
    /// - Output: нет.
    /// - What: использует прежний транспорт для обычного подключения, подставляя сессию только при явном вызове.
    /// - Dependencies: MimoServeClient, serverConnectionEnabled.
    package func connectToServeUsingSession(hostname: String, port: Int, session: URLSession?) async {
        let newClient = MimoServeClient(host: hostname, port: port, session: session)
        let ownerDefaults = defaults
        // A replacement connection cannot inherit old readiness while its
        // health request is in flight.
        serverConnected = false
        serverHost = hostname
        serverPort = port
        mimoClient = newClient
        ServerProviderCatalogStore.saveConnection(host: hostname, port: port, defaults: ownerDefaults)
        // An explicit connection opts into the startup probe from now on.
        ownerDefaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        let ownsProbe = {
            self.mimoClient === newClient && self.defaults === ownerDefaults
                && Self.serverConnectionEnabled(defaults: ownerDefaults)
        }

        do {
            let health = try await newClient.health()
            // A reconnect installs a new client even at the same address.
            // Stop retains the client object but revokes this opt-in.
            guard ownsProbe() else { return }
            serverConnected = health.healthy
            guard health.healthy, ownsProbe() else { return }
            notificationService.serverConnected()
            guard ownsProbe() else { return }
            await loadModelsFromServer()
            guard ownsProbe() else { return }
            await syncAccessLevelFromServer()
        } catch {
            guard ownsProbe() else { return }
            MyCoderAPIServer.appendLog("Connection failed: \(error)")
            serverConnected = false
            guard ownsProbe() else { return }
            notificationService.serverDisconnected()
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: на main actor сбрасывает подключение, провайдеров и уведомляет сервис.
    /// - Dependencies: `notificationService`, `serverConnected`, `serverProviders`.
    package func stopServe() {
        // Revoke readiness and the probe opt-in synchronously: neither an
        // in-flight health reply nor a new reader capture owns this stop.
        serverConnected = false
        defaults.set(false, forKey: "com.mycoder.serverConnectionEnabled")
        let stoppedClient = ObjectIdentifier(mimoClient)
        Task { @MainActor [weak self] in
            guard let self, ObjectIdentifier(self.mimoClient) == stoppedClient,
                  !Self.serverConnectionEnabled(defaults: self.defaults) else { return }
            self.notificationService.serverDisconnected()
            self.serverProviders = []
            ServerProviderCatalogStore.save([], defaults: self.defaults)
            guard !self.isRetiredProvider(self.selectedProviderID) else { return }
            if !self.customProviders.contains(where: { $0.id == self.selectedProviderID && $0.isEnabled }) {
                if let firstCustom = self.customProviders.first(where: { $0.type.supportsDirectAPI && $0.isEnabled }) {
                    self.selectProvider(firstCustom.id)
                } else {
                    self.selectedProviderID = ""
                    self.selectedModel = ""
                    self.selectedVariant = ""
                    self.defaults.set("", forKey: "com.mycoder.selectedProviderID")
                    self.defaults.set("", forKey: "com.mycoder.selectedModel")
                }
            } else {
                self.validateAndReconcileSelections()
            }
        }
    }
}
