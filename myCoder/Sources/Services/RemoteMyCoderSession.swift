import Foundation
import CryptoKit

/// Токен удалённого myCoder. Хранится в Keychain, никогда не попадает в логи
/// и не сериализуется в `app.state`.
protocol RemoteTokenStoring {
    func token() -> String?
    func save(_ token: String)
}

/// Keychain — единственное постоянное хранилище токена в приложении.
struct KeychainRemoteTokenStore: RemoteTokenStoring {
    private let service = "com.mycoder.remote.token"
    private let account = "local"

    func token() -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let attributes: [CFString: Any] = [kSecValueData: Data(token.utf8)]
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        } else {
            SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
    }
}

/// Тестовая реализация без Keychain (чистая, без побочных эффектов).
final class InMemoryRemoteTokenStore: RemoteTokenStoring {
    private var value: String?
    init(_ initial: String? = nil) { value = initial }
    func token() -> String? { value }
    func save(_ token: String) { value = token }
}

/// Общие константы и проверки защищённого удалённого соединения.
enum RemoteMyCoderSession {
    /// HTTPS-листнер для обмена токеном и сессионным ключом.
    static let tlsPort: UInt16 = 8767
    static let tokenHeader = "X-MyCoder-Token"
    static let sessionHeader = "X-MyCoder-Session"

    /// Возвращает (и при первом вызове создаёт) токен 256 бит.
    ///
    /// - Input: хранилище токена (по умолчанию Keychain).
    /// - Output: стабильный base64url токен.
    /// - What: генерирует случайный токен только если его ещё нет.
    /// - Dependencies: `RemoteTokenStoring`, системный ГПСЧ.
    static func token(store: RemoteTokenStoring = KeychainRemoteTokenStore()) -> String {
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
