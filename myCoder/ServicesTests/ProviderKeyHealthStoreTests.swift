import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.2: ключ, получивший 401/403, отдыхает 5 минут и
/// снова пробуется; остальные ключи пула продолжают работу.
@Suite("Здоровье API-ключей провайдера (книга, п. 1.2)")
struct ProviderKeyHealthStoreTests {

    private func defaults() throws -> UserDefaults {
        let suite = "key-health-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("Отклонённый ключ не используется 5 минут, потом снова пригоден")
    func cooldownExpires() throws {
        let defaults = try defaults()
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(ProviderKeyHealthStore.isEligible(providerID: "p1", key: "k1", now: start, defaults: defaults))
        ProviderKeyHealthStore.markRejected(providerID: "p1", key: "k1", now: start, defaults: defaults)
        #expect(!ProviderKeyHealthStore.isEligible(providerID: "p1", key: "k1",
                                                   now: start.addingTimeInterval(299), defaults: defaults))
        #expect(ProviderKeyHealthStore.isEligible(providerID: "p1", key: "k1",
                                                  now: start.addingTimeInterval(301), defaults: defaults))
        // Другой ключ и другой провайдер не задеты.
        #expect(ProviderKeyHealthStore.isEligible(providerID: "p1", key: "k2", now: start, defaults: defaults))
        #expect(ProviderKeyHealthStore.isEligible(providerID: "p2", key: "k1", now: start, defaults: defaults))
    }

    @Test("Отклонённый основной ключ уступает место ключу пула")
    func poolTakesOver() throws {
        let defaults = try defaults()
        let now = Date(timeIntervalSince1970: 1_000_000)
        ProviderKeyHealthStore.markRejected(providerID: "p1", key: "primary", now: now, defaults: defaults)
        let result = ProviderKeyHealthStore.eligible(
            providerID: "p1", primary: "primary", pool: ["pool1", "pool2"], now: now, defaults: defaults)
        #expect(result.primary == "pool1")
        #expect(result.pool == ["pool2", "primary"])
        #expect(result.deferred == 1)
    }

    @Test("Когда все ключи в кулдауне, используется самый старый отклонённый")
    func allCoolingFallsBackToOldest() throws {
        let defaults = try defaults()
        let now = Date(timeIntervalSince1970: 1_000_000)
        ProviderKeyHealthStore.markRejected(providerID: "p1", key: "new", now: now, defaults: defaults)
        ProviderKeyHealthStore.markRejected(providerID: "p1", key: "old", now: now.addingTimeInterval(-120), defaults: defaults)
        let result = ProviderKeyHealthStore.eligible(
            providerID: "p1", primary: "new", pool: ["old"], now: now, defaults: defaults)
        #expect(result.primary == "old")
        #expect(result.deferred == 2)
    }

    @Test("Отпечаток ключа стабилен и не раскрывает ключ")
    func fingerprint() {
        let a = ProviderKeyHealthStore.fingerprint("secret-key")
        #expect(a == ProviderKeyHealthStore.fingerprint("secret-key"))
        #expect(a != ProviderKeyHealthStore.fingerprint("secret-key-2"))
        #expect(!a.contains("secret"))
    }
}
