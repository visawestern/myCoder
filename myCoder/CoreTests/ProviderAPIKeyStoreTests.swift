import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore

/// Покрытие `ProviderAPIKeyStore` (фактически UserDefaults-стор, несмотря на имя):
/// saveAPIKey/getAPIKey/deleteAPIKey/hasAPIKey (roundtrip, не-найден →
/// ProviderAPIKeyError.notFound, удаление), getAllProviderIDs (только
/// api_key_*-ключи), saveSecret/getSecret/deleteSecret (roundtrip + notFound).
///
/// Каждый тест владеет зарегистрированным TestDefaults. Синтетические ключи
/// никогда не записываются в стандартный домен настроек приложения.
@MainActor
@Suite("ProviderAPIKeyStore — стор API-ключей", .serialized)
struct ProviderAPIKeyStoreTests {

    private let defaults = TestDefaults("provider-key-store")
    private var manager: ProviderAPIKeyStore {
        ProviderAPIKeyStore(defaultsSuiteName: defaults.suiteName)
    }

    /// ProviderAPIKeyError не Equatable — паттерн do/catch вместо #expect(throws:).
    private func expectNotFound(_ body: () throws -> Void) {
        do {
            try body()
            Issue.record("Expected ProviderAPIKeyError.notFound")
        } catch let error as ProviderAPIKeyError {
            guard case .notFound = error else {
                Issue.record("Expected notFound, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected ProviderAPIKeyError.notFound, got \(error)")
        }
    }

    // MARK: - API keys

    @Test("saveAPIKey/getAPIKey/hasAPIKey/deleteAPIKey: roundtrip")
    func apiKeyRoundTrip() throws {
        let providerID = "roundtrip-provider"
        try manager.saveAPIKey("synthetic-provider-value", for: providerID)

        #expect(manager.hasAPIKey(for: providerID))
        #expect(try manager.getAPIKey(for: providerID) == "synthetic-provider-value")

        try manager.deleteAPIKey(for: providerID)
        #expect(!manager.hasAPIKey(for: providerID))
        expectNotFound { _ = try manager.getAPIKey(for: providerID) }
    }

    @Test("getAPIKey: несуществующий провайдер — notFound")
    func apiKeyNotFound() {
        expectNotFound { _ = try manager.getAPIKey(for: "missing-provider") }
    }

    @Test("getAllProviderIDs: только api_key_* и наши провайдеры")
    func getAllProviderIDs() throws {
        let providerID = "listed-provider"
        try manager.saveAPIKey("k", for: providerID)
        try manager.saveSecret("s", identifier: "local-password")

        let ids = manager.getAllProviderIDs()
        #expect(ids.contains(providerID), "api_key_* ключ даёт provider id")
        #expect(!ids.contains("local-password"), "secret_* не провайдер")
        #expect(ids == [providerID])
    }

    // MARK: - Local provider passwords

    @Test("saveSecret/getSecret/deleteSecret: roundtrip + notFound")
    func secretRoundTrip() throws {
        let id = "local-provider-password"
        try manager.saveSecret("synthetic-local-password", identifier: id)
        #expect(try manager.getSecret(identifier: id) == "synthetic-local-password")
        try manager.deleteSecret(identifier: id)
        expectNotFound { _ = try manager.getSecret(identifier: id) }
    }

    @Test("Одинаковый идентификатор провайдера не связывает два тестовых домена")
    func sameIdentifierRemainsIsolated() throws {
        let id = "fixture-owner"
        try manager.saveAPIKey("synthetic-a", for: id)
        try manager.saveSecret("synthetic-a-secret", identifier: id)
        try withTestDefaults("provider-other-owner") { otherDefaults in
            let other = ProviderAPIKeyStore(defaultsSuiteName: otherDefaults.suiteName)
            #expect(!other.hasAPIKey(for: id))
            expectNotFound { _ = try other.getSecret(identifier: id) }
            try other.saveAPIKey("synthetic-b", for: id)
            try other.saveSecret("synthetic-b-secret", identifier: id)

            #expect(try manager.getAPIKey(for: id) == "synthetic-a")
            #expect(try manager.getSecret(identifier: id) == "synthetic-a-secret")
            try manager.deleteAPIKey(for: id)
            try manager.deleteSecret(identifier: id)
            #expect(try other.getAPIKey(for: id) == "synthetic-b")
            #expect(try other.getSecret(identifier: id) == "synthetic-b-secret")
        }
        #expect(!manager.hasAPIKey(for: id))
    }

    // MARK: - ProviderAPIKeyError

    @Test("ProviderAPIKeyError: описания случаев")
    func errorDescriptions() {
        #expect(ProviderAPIKeyError.notFound.errorDescription != nil)
        #expect(ProviderAPIKeyError.decodingError.errorDescription != nil)
        #expect(ProviderAPIKeyError.encodingError.errorDescription != nil)
        #expect(ProviderAPIKeyError.saveFailed(status: -25299).errorDescription != nil)
    }
}
