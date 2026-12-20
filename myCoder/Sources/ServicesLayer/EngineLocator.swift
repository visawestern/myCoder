import Foundation

import MyCoderCore
import MyCoderStorage
/// Информация о найденной сборке AntiBrowser.
package struct AntiBrowserEngineInfo {
    package let appURL: URL
    package let binaryURL: URL
    package let version: String

    package init(appURL: URL, binaryURL: URL, version: String) {
        self.appURL = appURL
        self.binaryURL = binaryURL
        self.version = version
    }

    package var isVerified: Bool { !version.isEmpty }
}

package enum EngineLocatorError: LocalizedError {
    case notFound

    package var errorDescription: String? {
        "Движок AntiBrowser не найден. Соберите его в ~/AntiBrowser/out156 или добавьте AntiBrowser.app в /Applications."
    }
}

/// Ищет установленную сборку AntiBrowser и проверяет её пригодность.
///
/// Источники поиска (по приоритету):
/// 1. Явный путь из настроек myCoder (UserDefaults `engine.path`).
/// 2. Вложенная AntiBrowser.app в ресурсах приложения.
/// 3. `~/AntiBrowser/out156/Chromium.app` (сборочная дерево).
/// 4. `/Applications/AntiBrowser.app`.
/// 5. `~/Applications/AntiBrowser.app`.
package enum EngineLocator {

    /// Пытается найти и проверить движок.
    /// - Input: `defaults` — откуда читать `engine.path` (приложение —
    ///   `.standard`, тесты — собственный `TestDefaults`, книга п. 6.3).
    /// - Output: AntiBrowserEngineInfo?
    /// - What: Пытается найти и проверить движок.
    /// - Dependencies: `AntiBrowserEngineInfo`, `UserDefaults.standard`, `Bundle.main`, `AntiBrowser.app`, `FileManager.default`, `AntiBrowser`
    package static func locate(defaults: UserDefaults = .standard) -> AntiBrowserEngineInfo? {
        let configuredPath = defaults.string(forKey: "engine.path")
        var fallbacks: [URL] = []
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("AntiBrowser.app") {
            fallbacks.append(bundled)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        fallbacks.append(home.appendingPathComponent("AntiBrowser/out156/Chromium.app"))
        fallbacks.append(URL(fileURLWithPath: "/Applications/AntiBrowser.app"))
        fallbacks.append(home.appendingPathComponent("Applications/AntiBrowser.app"))
        return locate(configuredPath: configuredPath, fallbackCandidates: fallbacks)
    }

    /// - Input: optional configured path and already ordered fallback URLs.
    /// - Output: first verified engine or nil.
    /// - What: checks only the supplied paths; does not read preferences or discover new locations.
    /// - Dependencies: `verify`.
    package static func locate(configuredPath: String?, fallbackCandidates: [URL]) -> AntiBrowserEngineInfo? {
        if let configuredPath, !configuredPath.isEmpty,
           let engine = verify(URL(fileURLWithPath: configuredPath)) {
            return engine
        }
        for candidate in fallbackCandidates {
            if let info = verify(candidate) {
                return info
            }
        }
        return nil
    }

    /// Проверяет, что по пути лежит рабочая сборка AntiBrowser, и возвращает
    /// её версию. Не запускает процесс — только бинарь и Info.plist.
    /// - Input: `appURL` — URL
    /// - Output: AntiBrowserEngineInfo?
    /// - What: Проверяет, что по пути лежит рабочая сборка AntiBrowser, и возвращает её версию. Не запускает процесс — только бинарь и Info.plist.
    /// - Dependencies: `AntiBrowserEngineInfo`, `Contents`, `MacOS`, `Chromium`, `FileManager.default`
    package static func verify(_ appURL: URL) -> AntiBrowserEngineInfo? {
        let binary = appURL.appendingPathComponent("Contents/MacOS/Chromium")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            return nil
        }
        let version = readBundleVersion(appURL: appURL) ?? ""
        return AntiBrowserEngineInfo(appURL: appURL, binaryURL: binary, version: version)
    }

    /// - Input: `appURL` — путь к .app.
    /// - Output: `CFBundleShortVersionString` или nil.
    /// - What: читает Info.plist и достаёт версию.
    /// - Dependencies: Foundation (`PropertyListSerialization`).
    private static func readBundleVersion(appURL: URL) -> String? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any] else {
            return nil
        }
        return dict["CFBundleShortVersionString"] as? String
    }
}
