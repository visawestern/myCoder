import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage

/// SQLite-хранилище архива промптов: схема создаётся миграцией v7,
/// импорт идемпотентен, поиск ранжирует по весам терма.
@Suite("Архив промптов — SQLite-хранилище")
struct PromptArchiveStoreTests {

    private func makeSnapshot(fragments: [PromptFragment], sha: String = String(repeating: "a", count: 64)) -> PromptArchiveSnapshot {
        let manifest = PromptArchiveManifest(
            source: "https://example.invalid/archive",
            commit: "c" + String(repeating: "0", count: 39),
            license: "MIT",
            licenseNotice: "MIT license (test)",
            fetchedAt: "2026-12-05T00:00:00Z",
            fragmentCount: fragments.count,
            jsonlSHA256: sha,
            jsonlBytes: fragments.reduce(0) { $0 + $1.bytes },
            categories: [:])
        return PromptArchiveSnapshot(manifest: manifest, data: Data(), fragments: fragments)
    }

    private func fragment(_ id: String, name: String, body: String,
                          description: String = "desc") -> PromptFragment {
        PromptFragment(id: id, file: "\(id).md", category: "system-prompt",
                       topic: id, name: name, description: description,
                       ccVersion: "2.1.0", meta: [:], sha256: "0",
                       body: body)
    }

    private func withInMemoryDatabase(_ body: (Connection) throws -> Void) throws {
        let manager = DatabaseManager(inMemory: true)
        let connection = try #require(manager.db)
        try body(connection)
    }

    @Test("миграция v7 создаёт таблицы архива в свежей базе")
    func migrationCreatesTables() throws {
        try withInMemoryDatabase { db in
            // Meta-таблица существует и отвечает (пусто — импорта не было).
            let meta = try PromptArchiveStore.meta(db)
            #expect(meta == nil)
            #expect(try PromptArchiveStore.fragmentCount(db) == 0)
        }
    }

    @Test("импорт: запись метаданных, идемпотентность, пересоздание при смене суммы")
    func importIsIdempotentAndChecksumChecked() throws {
        try withInMemoryDatabase { db in
            let fragments = [
                fragment("system-prompt-alpha-rules", name: "Alpha rules", body: "Always verify before acting"),
                fragment("system-prompt-beta-report", name: "Beta reporting", body: "Report outcomes honestly")
            ]
            let snapshot = makeSnapshot(fragments: fragments, sha: String(repeating: "a", count: 64))

            let first = try PromptArchiveStore.importSnapshot(snapshot, into: db)
            #expect(first == .imported(count: 2))
            let meta = try #require(try PromptArchiveStore.meta(db))
            #expect(meta.fragmentCount == 2)
            #expect(meta.bundleSHA256 == String(repeating: "a", count: 64))
            #expect(try PromptArchiveStore.fragmentCount(db) == 2)

            // Повторный импорт того же снапшота — no-op.
            let second = try PromptArchiveStore.importSnapshot(snapshot, into: db)
            #expect(second == .upToDate)

            // Снапшот с другой контрольной суммой — полная пересборка.
            let changed = makeSnapshot(fragments: [fragments[0]], sha: String(repeating: "b", count: 64))
            let third = try PromptArchiveStore.importSnapshot(changed, into: db)
            #expect(third == .imported(count: 1))
            #expect(try PromptArchiveStore.fragmentCount(db) == 1)
            #expect(try PromptArchiveStore.fragments(ids: ["system-prompt-beta-report"], from: db).isEmpty)
        }
    }

    @Test("поиск: совпадения по имени весят больше совпадений в теле")
    func searchRanksNameOverBody() throws {
        try withInMemoryDatabase { db in
            let fragments = [
                fragment("system-prompt-cache-rules", name: "cache discipline", body: "a short body"),
                fragment("system-prompt-other", name: "other", body: "cache " + String(repeating: "cache ", count: 30))
            ]
            _ = try PromptArchiveStore.importSnapshot(makeSnapshot(fragments: fragments), into: db)
            let hits = try PromptArchiveStore.search("cache", limit: 5, db: db)
            #expect(hits.first?.id == "system-prompt-cache-rules")
            #expect(hits.count == 2)
        }
    }

    @Test("поиск: пустой запрос ничего не находит; фильтр within ограничивает id")
    func searchFilters() throws {
        try withInMemoryDatabase { db in
            let fragments = [
                fragment("system-prompt-alpha", name: "alpha", body: "delta"),
                fragment("system-prompt-beta", name: "beta", body: "delta")
            ]
            _ = try PromptArchiveStore.importSnapshot(makeSnapshot(fragments: fragments), into: db)
            #expect(try PromptArchiveStore.search("   ", limit: 5, db: db).isEmpty)
            let filtered = try PromptArchiveStore.search("delta", limit: 5,
                                                         within: ["system-prompt-beta"], db: db)
            #expect(filtered.map(\.id) == ["system-prompt-beta"])
        }
    }

    @Test("fragments(ids:) сохраняет порядок запрошенных id")
    func fragmentsPreserveOrder() throws {
        try withInMemoryDatabase { db in
            let fragments = [
                fragment("system-prompt-one", name: "one", body: "one"),
                fragment("system-prompt-two", name: "two", body: "two"),
                fragment("system-prompt-three", name: "three", body: "three")
            ]
            _ = try PromptArchiveStore.importSnapshot(makeSnapshot(fragments: fragments), into: db)
            let loaded = try PromptArchiveStore.fragments(ids: ["system-prompt-three", "system-prompt-one"], from: db)
            #expect(loaded.map(\.id) == ["system-prompt-three", "system-prompt-one"])
        }
    }

    @Test("токенизация: кириллица, стоп-слова и короткие слова")
    func tokenize() {
        let tokens = PromptArchiveStore.tokenize("The quick brown лиса бегает быстро и прыгает")
        #expect(tokens.contains("quick"))
        #expect(tokens.contains("лиса"))
        #expect(!tokens.contains("the"))
        #expect(!tokens.contains("и"))
        let single = PromptArchiveStore.tokenize("ab a b")
        #expect(single.isEmpty)
    }

    @Test("реальный снапшот бандла импортируется целиком (1406 фрагментов)")
    func realBundleImportsWhole() throws {
        let snapshot = try PromptArchiveBundle.load()
        try withInMemoryDatabase { db in
            let result = try PromptArchiveStore.importSnapshot(snapshot, into: db)
            #expect(result == .imported(count: snapshot.fragments.count))
            #expect(try PromptArchiveStore.fragmentCount(db) == snapshot.fragments.count)
            // Поисковый индекс реально построен: слово из известного фрагмента находится.
            let hits = try PromptArchiveStore.search("security", limit: 5, db: db)
            #expect(!hits.isEmpty)
        }
    }
}
