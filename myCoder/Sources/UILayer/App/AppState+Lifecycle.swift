import Foundation

import MyCoderCore
import MyCoderServices

/// Запуск состояния приложения: подписки на уведомления и старт базы с
/// подключением к серверу. Вынесено из инициализатора `AppState`
/// (книга, п. 3.2: файл состояния короче 300 строк).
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
    /// - What: инициализирует базу и миграции, затем подключается к серверу,
    ///   только если пользователь подключался к нему раньше: автоматический
    ///   опрос импортировал бы каталог провайдеров чужого инструмента.
    /// - Dependencies: `initializeDatabase`, `serverConnectionEnabled`.
    func startDatabaseAndServerConnection() {
        // Initialize database and perform migrations
        Task {
            await initializeDatabase()
            // Attempt server connection (non-blocking) — only when the user
            // explicitly connected to a server before. An automatic probe
            // would import another tool's provider catalog (user directive).
            if Self.serverConnectionEnabled(defaults: defaults) {
                serverConnectionManager?.attemptConnection()
            }
        }
    }
}
