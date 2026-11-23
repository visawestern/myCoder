import Foundation
import Testing
@testable import myCoder

/// Покрытие `KeychainManager` (фактически UserDefaults-стор, несмотря на имя):
/// saveAPIKey/getAPIKey/deleteAPIKey/hasAPIKey (roundtrip, не-найден →
/// KeychainError.notFound, удаление), migrateAPIKeysFromPlainStorage
/// (перенос plain-ключей), getAllProviderIDs (только api_key_*-ключи),
/// deprecated saveSecret/getSecret/deleteSecret и saveEncryptedData/
/// getEncryptedData/deleteEncryptedData (roundtrip + notFound).
///
/// UserDefaults.standard — единственное хранилище; все ключи с префиксом
/// тестового UUID и cleanup в defer (как SendRoutingTests с Keychain).
@MainActor
@Suite("KeychainManager — стор API-ключей", .serialized)
struct KeychainManagerTests {

    private let manager = KeychainManager.shared
    private let tag = UUID().uuidString.prefix(8)
    private let tracker = KeyTracker()

    /// Класс-коллектор: мутации через ссылку — suite-структ неизменяема.
    private final class KeyTracker {
        private(set) var keys: [String] = []
        func track(_ key: String) { keys.append(key) }
        func cleanup() {
            for key in keys { UserDefaults.standard.removeObject(forKey: key) }
            keys.removeAll()
        }
    }

    @discardableResult
    private func track(_ key: String) -> String {
        tracker.track(key)
        return key
    }

    /// KeychainError не Equatable — паттерн do/catch вместо #expect(throws:).
    private func expectNotFound(_ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected KeychainError.notFound")
        } catch let error as KeychainError {
            if case .notFound = error {
                #expect(true, "notFound для отсутствующего ключа")
            } else {
                Issue.record("Expected notFound, got \(error)")
            }
        } catch {
            Issue.record("Expected KeychainError.notFound, got \(error)")
        }
    }

    private func cleanup() { tracker.cleanup() }

    // MARK: - API keys

    @Test("saveAPIKey/getAPIKey/hasAPIKey/deleteAPIKey: roundtrip")
    func apiKeyRoundTrip() throws {
        defer { cleanup() }
        let providerID = "kc-\(tag)"
        try manager.saveAPIKey("secret-\(tag)", for: providerID)
        track("api_key_\(providerID)")

        #expect(manager.hasAPIKey(for: providerID))
        #expect(try manager.getAPIKey(for: providerID) == "secret-\(tag)")

        try manager.deleteAPIKey(for: providerID)
        #expect(!manager.hasAPIKey(for: providerID))
        expectNotFound { _ = try manager.getAPIKey(for: providerID) }
    }

    @Test("getAPIKey: несуществующий провайдер — notFound")
    func apiKeyNotFound() {
        defer { cleanup() }
        expectNotFound { _ = try manager.getAPIKey(for: "nope-\(tag)") }
    }

    @Test("migrateAPIKeysFromPlainStorage: plain-ключи перенесены")
    func migrate() throws {
        defer { cleanup() }
        let first = "mig-\(tag)-1"
        let second = "mig-\(tag)-2"
        try manager.migrateAPIKeysFromPlainStorage(providers: [
            (id: first, key: "k1"), (id: second, key: "k2")
        ])
        track("api_key_\(first)")
        track("api_key_\(second)")
        #expect(try manager.getAPIKey(for: first) == "k1")
        #expect(try manager.getAPIKey(for: second) == "k2")
    }

    @Test("getAllProviderIDs: только api_key_* и наши провайдеры")
    func getAllProviderIDs() throws {
        defer { cleanup() }
        let providerID = "all-\(tag)"
        try manager.saveAPIKey("k", for: providerID)
        track("api_key_\(providerID)")
        try manager.saveSecret("s", identifier: "sec-\(tag)")
        track("secret_sec-\(tag)")

        let ids = manager.getAllProviderIDs()
        #expect(ids.contains(providerID), "api_key_* ключ даёт provider id")
        #expect(!ids.contains("sec-\(tag)"), "secret_* не провайдер")
        // Сторонний ключ standard-defaults не выдумывается.
        #expect(ids.allSatisfy { !$0.isEmpty })
    }

    // MARK: - deprecated secrets

    @Test("saveSecret/getSecret/deleteSecret: roundtrip + notFound")
    func secretRoundTrip() throws {
        defer { cleanup() }
        let id = "sec-\(tag)"
        try manager.saveSecret("token-\(tag)", identifier: id)
        track("secret_\(id)")
        #expect(try manager.getSecret(identifier: id) == "token-\(tag)")
        try manager.deleteSecret(identifier: id)
        expectNotFound { _ = try manager.getSecret(identifier: id) }
    }

    @Test("saveEncryptedData/getEncryptedData/deleteEncryptedData: roundtrip")
    func encryptedRoundTrip() throws {
        defer { cleanup() }
        let id = "enc-\(tag)"
        let payload = Data([0x00, 0x01, 0xFF])
        try manager.saveEncryptedData(payload, identifier: id)
        track("encrypted_\(id)")
        #expect(try manager.getEncryptedData(identifier: id) == payload)
        try manager.deleteEncryptedData(identifier: id)
        expectNotFound { _ = try manager.getEncryptedData(identifier: id) }
    }

    // MARK: - KeychainError

    @Test("KeychainError: описания случаев")
    func errorDescriptions() {
        defer { cleanup() }
        #expect(KeychainError.notFound.errorDescription != nil)
        #expect(KeychainError.decodingError.errorDescription != nil)
        #expect(KeychainError.encodingError.errorDescription != nil)
        #expect(KeychainError.saveFailed(status: -25299).errorDescription != nil)
    }
}