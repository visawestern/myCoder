import Foundation
import CryptoKit

/// Токен удалённого myCoder. Хранится в обычном `UserDefaults` (по просьбе
/// пользователя), никогда не попадает в логи и не сериализуется в `app.state`.
protocol RemoteTokenStoring {
    /// Требование хранилища: прочитать сохранённый токен.
    ///
    /// - Input: нет.
    /// - Output: токен или nil, если его ещё нет.
    /// - What: чтение без побочных эффектов.
    /// - Dependencies: зависит от реализации.
    func token() -> String?
    /// Требование хранилища: сохранить токен.
    ///
    /// - Input: токен.
    /// - Output: нет.
    /// - What: перезаписывает прежнее значение.
    /// - Dependencies: зависит от реализации.
    func save(_ token: String)
}

/// Обычное хранилище настроек приложения — `UserDefaults` (без Keychain).
struct UserDefaultsRemoteTokenStore: RemoteTokenStoring {
    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = "mycoder.remote.token") {
        self.defaults = defaults
        self.key = key
    }

    /// Читает токен из `UserDefaults`.
    ///
    /// - Input: нет.
    /// - Output: токен или nil.
    /// - What: строка по ключу `key` (по умолчанию `mycoder.remote.token`), хранится открыто — по решению пользователя, без Keychain.
    /// - Dependencies: `UserDefaults`.
    func token() -> String? { defaults.string(forKey: key) }
    /// Записывает токен в `UserDefaults`.
    ///
    /// - Input: токен.
    /// - Output: нет.
    /// - What: перезаписывает значение по ключу `key`.
    /// - Dependencies: `UserDefaults`.
    func save(_ token: String) { defaults.set(token, forKey: key) }
}

/// Изолированная реализация для тестов (чистая, без побочных эффектов).
final class InMemoryRemoteTokenStore: RemoteTokenStoring {
    private var value: String?
    init(_ initial: String? = nil) { value = initial }
    /// Отдаёт токен из памяти (для тестов).
    ///
    /// - Input: нет.
    /// - Output: токен или nil.
    /// - What: возвращает текущее значение без обращения к диску.
    /// - Dependencies: нет.
    func token() -> String? { value }
    /// Запоминает токен в памяти (для тестов).
    ///
    /// - Input: токен.
    /// - Output: нет.
    /// - What: заменяет значение; на диск ничего не пишется.
    /// - Dependencies: нет.
    func save(_ token: String) { value = token }
}

/// Общие константы и проверки удалённого соединения (HTTP + GCM-конверт).
enum RemoteMyCoderSession {
    /// Порт удалённого листнера: обычный HTTP, тело — AES-128-GCM конверт.
    /// Имя `tlsPort` историческое (TLS не используется), оставлено ради API.
    static let tlsPort: UInt16 = 8767
    static let tokenHeader = "X-MyCoder-Token"
    static let sessionHeader = "X-MyCoder-Session"

    /// Возвращает (и при первом вызове создаёт) токен 256 бит.
    ///
    /// - Input: хранилище токена (по умолчанию UserDefaults).
    /// - Output: стабильный base64url токен.
    /// - What: генерирует случайный токен только если его ещё нет.
    /// - Dependencies: `RemoteTokenStoring`, системный ГПСЧ.
    static func token(store: RemoteTokenStoring = UserDefaultsRemoteTokenStore()) -> String {
        if let existing = store.token(), !existing.isEmpty { return existing }
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        store.save(token)
        return token
    }

    /// Сравнение токенов за фиксированное время (без утечки по времени).
    ///
    /// - Input: предъявленный и ожидаемый токены.
    /// - Output: true только при побайтовом совпадении.
    /// - What: XOR-аккумулятор по всем байтам, без раннего выхода.
    /// - Dependencies: нет.
    static func isValidToken(_ candidate: String, expected: String) -> Bool {
        guard !expected.isEmpty else { return false }
        let actual = Array(candidate.utf8)
        let wanted = Array(expected.utf8)
        var difference: UInt8 = 0
        for index in 0..<max(actual.count, wanted.count) {
            let left = index < actual.count ? actual[index] : 0
            let right = index < wanted.count ? wanted[index] : 0
            difference |= left ^ right
        }
        return difference == 0 && actual.count == wanted.count
    }
}
