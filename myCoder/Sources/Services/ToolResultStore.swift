import Foundation

/// Метаданные результата вызова инструмента, известные ещё до загрузки
/// самого текста. История чата грузится в «lite»-режиме: вместо текста
/// результата приходит только этот факт, поэтому спойлеры открываются
/// лениво (по требованию), а не тащат все выды тулов при открытии чата.
struct ToolResultMeta: Equatable {
    /// Идентификатор вызова (callID): ключ, по которому результат
    /// запрашивается из хранилища.
    let callID: String
    /// True, когда в хранилище существует непустой текст результата.
    let hasStoredResult: Bool
    /// Длина хранимого текста результата (символы), 0 — когда результата
    /// нет. Позволяет оценивать объём/токены без чтения текста.
    let length: Int
}

/// RAM-хранилище текстов результатов тулов. Живёт только в памяти
/// программы (никогда не пишет на диск), очищается при выходе.
/// Записи попадают сюда при ленивой подгрузке спойлеров и
/// переиспользуются при повторном открытии, переключении чатов и
/// ресайкле строк — база не опрашивается повторно.
///
/// Объём ограничен `byteLimit` (UTF-8 байты текстов): при превышении
/// вытесняются самые старые записи (аудит 2026-12-11, F45). Раньше кэш
/// рос без предела за всю жизнь процесса. Вытесненный результат просто
/// перечитывается из БД при следующем открытии.
///
/// Вход: `insert` — пара «callID → текст результата»; `get` — callID.
/// Выход: текст результата; счётчики попаданий/промахов/вставок.
/// Зависимости: нет (чистое хранилище, MainActor).
@MainActor
final class ToolResultStore {
    static let shared = ToolResultStore()

    /// Default cap: 32 MB of result text. `nonisolated`: неизменяемая
    /// константа, а значение по умолчанию init — не изолированный контекст.
    nonisolated static let defaultByteLimit = 32 * 1024 * 1024

    let byteLimit: Int
    private(set) var results: [String: String] = [:]
    private(set) var totalBytes = 0
    private(set) var hits = 0
    private(set) var misses = 0
    private(set) var inserts = 0
    /// Keys in insertion order, oldest first (eviction order).
    private var order: [String] = []

    /// - Input: предел объёма в байтах UTF-8.
    /// - Output: пустое хранилище.
    /// - What: создаёт хранилище с заданным пределом.
    /// - Dependencies: нет.
    init(byteLimit: Int = ToolResultStore.defaultByteLimit) {
        self.byteLimit = byteLimit
    }

    /// Достать результат по callID. Считает попадание/промах.
    func get(_ key: String) -> String? {
        if let value = results[key] {
            hits += 1
            return value
        }
        misses += 1
        return nil
    }

    /// Пакетно сохранить результаты (перезаписывает существующие ключи),
    /// затем вытеснить самые старые записи сверх `byteLimit`.
    func insert(_ values: [String: String]) {
        for (key, value) in values {
            if let old = results[key] {
                totalBytes -= old.utf8.count
                order.removeAll { $0 == key }
            }
            results[key] = value
            totalBytes += value.utf8.count
            order.append(key)
        }
        inserts += values.count
        evictOverLimit()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: удаляет самые старые записи, пока объём больше `byteLimit`.
    /// - Dependencies: нет.
    private func evictOverLimit() {
        var dropCount = 0
        while totalBytes > byteLimit, dropCount < order.count {
            let key = order[dropCount]
            totalBytes -= results.removeValue(forKey: key)?.utf8.count ?? 0
            dropCount += 1
        }
        if dropCount > 0 { order.removeFirst(dropCount) }
    }

    /// Полностью очистить хранилище (тесты/выход).
    func reset() {
        results = [:]
        order = []
        totalBytes = 0
        hits = 0
        misses = 0
        inserts = 0
    }
}

/// Загрузчик результатов тулов для UI: сначала RAM (`ToolResultStore`),
/// затем одним пакетным запросом БД. Найденное сохраняется в store, чтобы
/// повторные открытия спойлеров и переключения чатов не лезли в базу.
///
/// Вход: `steps` — шаги вызовов инструментов.
/// Выход: словарь «ключ хранилища → текст результата» для всех шагов,
/// у которых результат существует.
/// Зависимости: `ToolCallRequestLogic`, `ToolResultHydrationLogic`,
/// `ToolResultStore`, `DatabaseManager.getToolResults`.
@MainActor
enum ToolResultLoader {
    static func load(for steps: [ToolCallInspectorStep]) -> [String: String] {
        let keys = ToolCallRequestLogic.keysToLoad(steps)
        guard !keys.isEmpty else { return [:] }
        let split = ToolResultHydrationLogic.splitKeys(keys, memory: ToolResultStore.shared.results)
        var available = split.fromMemory
        if !split.missing.isEmpty {
            let fromDB = (try? DatabaseManager.shared.getToolResults(callIDs: split.missing)) ?? [:]
            available.merge(fromDB) { _, new in new }
            ToolResultStore.shared.insert(fromDB)
        }
        return available
    }
}
