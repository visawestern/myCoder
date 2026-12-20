import Foundation

import MyCoderCore
import MyCoderStorage
/// Менеджер мостов чатов: один движок AntiBrowser, один мост (REST) на чат.
/// Повторный вход в тот же чат возвращает тот же мост: браузер хранит
/// вкладку по ключу (`tab_key`) и переиспользует её — копий браузера и
/// вкладок не плодится.
@MainActor
package final class AntiBrowserTabManager {

    /// Общий экземпляр процесса (книга, п. 3.4): вкладки принадлежат
    /// единственному движку (`EngineStatusCenter.shared`), ключ вкладки — чат.
    package static let shared = AntiBrowserTabManager()

    /// Единый ключ вкладки/моста для чата (совпадает с tab_key браузера).
    /// Чистая сборка строки, поэтому не требует главного актора.
    /// - Input: `providerID` — String, `projectID` — String, `chatID` — String
    /// - Output: String
    /// - What: Единый ключ вкладки/моста для чата (совпадает с tab_key браузера). Чистая сборка строки, поэтому не требует главного актора.
    /// - Dependencies: нет
    package nonisolated static func makeKey(providerID: String, projectID: String, chatID: String) -> String {
        "\(providerID)|\(projectID)|\(chatID)"
    }

    /// Стандартный путь профиля движка. Используется, пока EngineStatusCenter
    /// ещё не настроил менеджер (ленивый старт: первый мост до запуска
    /// движка уже должен знать, где профиль, чтобы поднять его).
    /// - Input: нет
    /// - Output: URL
    /// - What: Стандартный путь профиля движка. Используется, пока EngineStatusCenter ещё не настроил менеджер (ленивый старт: первый мост до запуска движка уже должен знать, где профиль, чтобы поднять его).
    /// - Dependencies: `FileManager.default`, `Library`, `Application`, `Support`, `MyCoder`, `AntiBrowserProfile`
    package static func defaultProfileDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MyCoder/AntiBrowserProfile")
    }

    private var bridges: [String: AntiBrowserAutomationBridge] = [:]
    private var apiPort = 5390
    private var profileDir: URL?

    private init() {}

    /// Устанавливает конфигурацию после готовности движка.
    /// - Input: `apiPort` — Int, `profileDir` — URL
    /// - Output: нет
    /// - What: Устанавливает конфигурацию после готовности движка.
    /// - Dependencies: нет
    package func configure(apiPort: Int, profileDir: URL) {
        self.apiPort = apiPort
        self.profileDir = profileDir
        // Мосты, созданные до готовности движка (пустой токен), тоже
        // получают актуальные порт и профиль.
        for bridge in bridges.values {
            bridge.configure(apiPort: apiPort, profileDir: profileDir)
        }
    }

    /// Возвращает (создавая при необходимости) мост для ключа чата.
    /// - Input: `tabKey` — String
    /// - Output: AntiBrowserAutomationBridge
    /// - What: Возвращает (создавая при необходимости) мост для ключа чата.
    /// - Dependencies: `AntiBrowserAutomationBridge`
    package func bridge(tabKey: String) -> AntiBrowserAutomationBridge {
        let key = tabKey.isEmpty ? "default" : tabKey
        if let existing = bridges[key] {
            return existing
        }
        // До конфигурации EngineStatusCenter используем стандартный профиль,
        // чтобы первый REST-запрос мог лениво поднять движок.
        let bridge = AntiBrowserAutomationBridge(
            tabKey: key,
            apiPort: apiPort,
            profileDir: profileDir ?? Self.defaultProfileDir())
        bridges[key] = bridge
        return bridge
    }

    /// Живая ли сессия AntiBrowser: мост уже создан (browser_fetch или
    /// веб-чат), то есть движок реально используется. Нужно кнопке
    /// «Браузер», чтобы появляться при любой работе браузера, даже без
    /// настроенных веб-провайдеров (owner directive 2026-12-03).
    package var hasLiveSession: Bool {
        bridges.isEmpty == false
    }

    /// - Input: `key` — ключ браузера ("" → "default").
    /// - Output: нет.
    /// - What: удаляет bridge из словаря.
    /// - Dependencies: `bridges`.
    package func release(key: String) {
        bridges.removeValue(forKey: key.isEmpty ? "default" : key)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает все bridge-и.
    /// - Dependencies: `bridges`.
    package func releaseAll() {
        bridges.removeAll()
    }

    /// Тестовый хук: сбрасывает конфигурацию менеджера. Синглтон переживает
    /// suites'ы одного процесса — без сброса мосты следующего движка
    /// указывали бы на порт предыдущего (уже остановленного).
    /// - Input: нет
    /// - Output: нет
    /// - What: Тестовый хук: сбрасывает конфигурацию менеджера. Синглтон переживает suites'ы одного процесса — без сброса мосты следующего движка указывали бы на порт предыдущего (уже остановленного).
    /// - Dependencies: нет
    package func resetConfiguration() {
        bridges.removeAll()
        apiPort = 5390
        profileDir = nil
    }

    /// Все активные мосты (ключ → мост) для диагностики/API.
    /// - Input: нет
    /// - Output: [(key: String, bridge: AntiBrowserAutomationBridge)]
    /// - What: Все активные мосты (ключ → мост) для диагностики/API.
    /// - Dependencies: `AntiBrowserAutomationBridge`
    package func allBridges() -> [(key: String, bridge: AntiBrowserAutomationBridge)] {
        bridges.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }
}
