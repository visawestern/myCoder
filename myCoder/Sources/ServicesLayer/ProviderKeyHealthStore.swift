import Foundation

import MyCoderCore
import MyCoderStorage
/// Здоровье API-ключей провайдера (книга улучшений, п. 1.2): ключ, получивший
/// 401/403, временно исключается из пула, но не навсегда — через 5 минут он
/// снова пробуется (баланс могли пополнить, лимит мог сброситься).
///
/// Input: provider id + ключ + момент времени.
/// Output: решение «ключ сейчас пригоден» и порядок пригодных ключей.
/// Dependencies: `UserDefaults`.
package enum ProviderKeyHealthStore {
    package static let storageKey = "com.mycoder.providerKeyHealth"
    /// Сколько секунд отклонённый ключ не используется.
    package static let cooldownSeconds: TimeInterval = 5 * 60

    /// - Input: сырой API-ключ.
    /// - Output: стабильный hex-отпечаток (FNV-1a).
    /// - What: сырой ключ в настройках здоровья не хранится.
    /// - Dependencies: нет.
    package static func fingerprint(_ key: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// - Input: дом настроек.
    /// - Output: карта «провайдер → отпечаток ключа → время отклонения».
    /// - What: битые данные считаются пустой картой.
    /// - Dependencies: `UserDefaults`, `JSONDecoder`.
    private static func load(defaults: UserDefaults) -> [String: [String: Double]] {
        guard let data = defaults.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: [String: Double]].self, from: data) else {
            return [:]
        }
        return map
    }

    /// - Input: карта здоровья и дом настроек.
    /// - Output: нет.
    /// - What: пишет карту одним JSON-значением под `storageKey`.
    /// - Dependencies: `UserDefaults`, `JSONEncoder`.
    private static func save(_ map: [String: [String: Double]], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// - Input: id провайдера, отклонённый ключ, время и дом настроек.
    /// - Output: нет.
    /// - What: запоминает 401/403 на 5 минут; записи старше суток вычищаются.
    /// - Dependencies: `fingerprint`, `load`, `save`.
    package static func markRejected(providerID: String, key: String,
                                     now: Date = Date(), defaults: UserDefaults = .standard) {
        var map = load(defaults: defaults)
        var keys = map[providerID] ?? [:]
        keys[fingerprint(key)] = now.timeIntervalSince1970
        // Записи старше суток не нужны: ключ давно снова в работе.
        let cutoff = now.timeIntervalSince1970 - 24 * 60 * 60
        keys = keys.filter { $0.value >= cutoff }
        map[providerID] = keys
        save(map, defaults: defaults)
    }

    /// - Input: id провайдера, ключ, время и дом настроек.
    /// - Output: true, если ключ не отклонялся последние 5 минут.
    /// - What: истёкший кулдаун делает ключ снова пригодным.
    /// - Dependencies: `fingerprint`, `load`, `cooldownSeconds`.
    package static func isEligible(providerID: String, key: String,
                                   now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let rejectedAt = load(defaults: defaults)[providerID]?[fingerprint(key)] else {
            return true
        }
        return now.timeIntervalSince1970 - rejectedAt >= cooldownSeconds
    }

    /// Отфильтровать основной ключ и пул: сначала пригодные в исходном
    /// порядке, непригодные не выбрасываются совсем, а уходят в конец
    /// (когда все в кулдауне, попытка всё равно делается самым старым ключом).
    ///
    /// - Input: id провайдера, основной ключ, пул, время.
    /// - Output: основной ключ и пул для запроса, число отложенных ключей.
    /// - What: пригодные идут в исходном порядке, остывающие — в конец по
    ///   времени отклонения; если остывают все, попытка делается самым старым.
    /// - Dependencies: `fingerprint`, `load`, `cooldownSeconds`.
    package static func eligible(providerID: String, primary: String?, pool: [String],
                                 now: Date = Date(),
                                 defaults: UserDefaults = .standard) -> (primary: String?, pool: [String], deferred: Int) {
        var seen = Set<String>()
        let all = ([primary].compactMap { $0 } + pool).filter { key in
            guard !key.isEmpty, !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }
        let map = load(defaults: defaults)[providerID] ?? [:]
        /// - Input: ключ.
        /// - Output: время отклонения, если кулдаун ещё идёт, иначе nil.
        /// - What: общий критерий пригодности внутри `eligible`.
        /// - Dependencies: `fingerprint`, `cooldownSeconds`.
        func rejectedAt(_ key: String) -> Double? {
            guard let stamp = map[fingerprint(key)] else { return nil }
            return now.timeIntervalSince1970 - stamp < cooldownSeconds ? stamp : nil
        }
        let healthy = all.filter { rejectedAt($0) == nil }
        let cooling = all.filter { rejectedAt($0) != nil }
            .sorted { (rejectedAt($0) ?? 0) < (rejectedAt($1) ?? 0) }
        let ordered = healthy + cooling
        return (ordered.first, ordered.dropFirst().map { $0 }, cooling.count)
    }

    /// - Input: id провайдера (nil — всё) и дом настроек.
    /// - Output: нет.
    /// - What: забывает историю отклонений (тест или удаление провайдера).
    /// - Dependencies: `load`, `save`.
    package static func clear(providerID: String? = nil, defaults: UserDefaults = .standard) {
        guard let providerID else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        var map = load(defaults: defaults)
        map.removeValue(forKey: providerID)
        save(map, defaults: defaults)
    }
}
