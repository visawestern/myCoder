import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// RAM-хранилище результатов тулов: живёт только в памяти программы, не
/// пишет на диск и очищается при выходе. Покрывает попадания/промахи,
/// пакетную вставку и дозагрузку.
@MainActor
@Suite("RAM-хранилище результатов тулов (ToolResultStore)", .serialized)
struct ToolResultStoreTests {

    /// Своё хранилище у каждого теста (книга, п. 3.4).
    private let store: ToolResultStore

    init() {
        store = ToolResultStore()
    }

    @Test("get возвращает сохранённый результат и считает попадание")
    func getReturnsStored() {
        store.insert(["call-1": "{\"ok\":true}"])
        #expect(store.get("call-1") == "{\"ok\":true}")
        #expect(store.hits == 1)
    }

    @Test("get по отсутствующему ключу возвращает nil и считает промах")
    func getMissingCountsMiss() {
        #expect(store.get("call-missing") == nil)
        #expect(store.misses == 1)
    }

    @Test("insert пакетно перезаписывает и считает вставки")
    func insertBatchOverwrites() {
        store.insert(["a": "1", "b": "2"])
        store.insert(["b": "22", "c": "3"])
        #expect(store.results == ["a": "1", "b": "22", "c": "3"])
        #expect(store.inserts == 4)
    }

    @Test("reset очищает данные и счётчики")
    func resetClearsEverything() {
        store.insert(["a": "1"])
        _ = store.get("a")
        store.reset()
        #expect(store.results.isEmpty)
        #expect(store.hits == 0)
        #expect(store.misses == 0)
        #expect(store.inserts == 0)
    }

    @Test("повторная вставка того же ключа не растит память дублями")
    func idempotentInsert() {
        store.insert(["k": "v"])
        store.insert(["k": "v"])
        #expect(store.results.count == 1)
    }

    // MARK: - ToolResultLoader (coverage 2026-11-24)

    @Test("loader: нет шагов с незагруженным результатом — пустой словарь")
    func loaderNoKeys() {
        let steps = [
            ToolCallInspectorStep(id: "s1", name: "read_file", args: "{}",
                                  result: "already", hasStoredResult: true),
            ToolCallInspectorStep(id: "s2", name: "edit", args: "{}",
                                  result: nil, hasStoredResult: false)
        ]
        #expect(ToolResultLoader.load(for: steps, store: store).isEmpty)
    }

    @Test("loader: результат уже в RAM — без обращения к БД")
    func loaderFromMemory() {
        store.insert(["call-1": "{\"ok\":true}"])
        let steps = [
            ToolCallInspectorStep(id: "s1", name: "read_file", args: "{}",
                                  result: nil, callID: "call-1", hasStoredResult: true)
        ]
        let loaded = ToolResultLoader.load(for: steps, store: store)
        #expect(loaded["call-1"] == "{\"ok\":true}")
    }

    @Test("предел объёма: вытесняются самые старые записи (F45)")
    func evictsOldestOverLimit() {
        let store = ToolResultStore(byteLimit: 10)
        store.insert(["a": "12345"])
        store.insert(["b": "12345"])
        store.insert(["c": "123"])
        #expect(store.results["a"] == nil)
        #expect(store.results["b"] == "12345")
        #expect(store.results["c"] == "123")
        #expect(store.totalBytes == 8)
        // Перезапись ключа учитывает только новый текст.
        store.insert(["b": "1"])
        #expect(store.totalBytes == 4)
    }
}
