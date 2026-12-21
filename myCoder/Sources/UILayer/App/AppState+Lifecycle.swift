import Foundation

import MyCoderCore
import MyCoderServices

/// Scene-owned subscriptions and restoration of an already opted-in connection.
extension AppState {
    /// - Input: нет.
    /// - Output: нет.
    /// - What: подписывает состояние на смену провайдеров, подагентов и
    ///   метаданных моделей; подписки снимает `deinit`.
    /// - Dependencies: `NotificationCenter`.
    func installNotificationObservers() {
        providersObserver = NotificationCenter.default.addObserver(
            forName: .providersChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // A local provider's enabled state is part of cached readiness.
                self?.invalidateProviderConnectedCache()
                self?.providerCatalogRevision &+= 1
            }
        }

        subagentObserver = NotificationCenter.default.addObserver(
            forName: .subagentSessionChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSubagentSessions()
                self?.reloadSidebarChildrenForSelectedProject()
            }
        }

        modelMetadataObserver = NotificationCenter.default.addObserver(
            forName: .modelMetadataChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.modelMetadataRevision &+= 1
            }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: reconnect on app launch only if the user previously opted in.
    /// - Dependencies: `serverConnectionEnabled`, `serverConnectionManager`.
    package func restoreOptedInServerConnectionAfterLaunch() {
        // An automatic probe must not import a provider catalog from another
        // tool. This keeps the same opt-in check as the former init task.
        if Self.serverConnectionEnabled(defaults: defaults) {
            serverConnectionManager?.attemptConnection()
        }
    }
}
