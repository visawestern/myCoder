import Foundation
import SQLite
import MyCoderCore

/// SQLite-хранилище архива промптов Claude Code (таблицы
/// `prompt_archive_meta` / `prompt_fragment` / `prompt_fragment_term`,
/// создаются миграцией v7).
///
/// Архив — справочные данные: они поставляются с приложением (снапшот в
/// бандле, проверенный по контрольной сумме), поэтому импорт идемпотентен:
/// повторный вызов с тем же снапшотом ничего не пишет, смена снапшота
/// пересобирает таблицы целиком в одной транзакции.
///
/// Чтение — по весовым термам: id/имя фрагмента весят больше описания,
/// описание — больше тела. Поиск нужен только для выборки под задачу и не
/// используется для «угодливых» подсказок модели — только для кандидатов.
package enum PromptArchiveStore {

    package struct Meta: Equatable {
        package let commitSHA: String
        package let bundleSHA256: String
        package let license: String
        package let fragmentCount: Int
        package let importedAt: Date

        package init(commitSHA: String, bundleSHA256: String, license: String, fragmentCount: Int, importedAt: Date) {
            self.commitSHA = commitSHA
            self.bundleSHA256 = bundleSHA256
            self.license = license
            self.fragmentCount = fragmentCount
            self.importedAt = importedAt
        }
    }

    package enum ImportResult: Equatable {
        case imported(count: Int)
        case upToDate
    }

    package struct SearchHit: Equatable {
        package let id: String
        package let score: Int

        package init(id: String, score: Int) {
            self.id = id
            self.score = score
        }
    }

    // MARK: - Import

    /// Импортирует снапшот, если бандл новее записанного в БД.
    ///
    /// - Input: проверенный снапшот (из `PromptArchiveBundle.load()`).
    /// - Output: `.imported` с числом фрагментов или `.upToDate`.
    /// - What: метаданные сравниваются по SHA-256 JSONL; при расхождении или
    ///   отсутствии записи таблицы пересоздаются целиком в одной транзакции —
    ///   частично импортированный архив невозможен.
    /// - Input: `snapshot` — PromptArchiveSnapshot, `db` — Connection
    /// - Output: ImportResult
    /// - What: Импортирует снапшот, если бандл новее записанного в БД.
    /// - Dependencies: `PromptArchiveSnapshot`, `Connection`, `ImportResult`, `DELETE`, `FROM`, `INSERT`
    package static func importSnapshot(_ snapshot: PromptArchiveSnapshot,
                               into db: Connection) throws -> ImportResult {
        if let existing = try meta(db),
           existing.bundleSHA256 == snapshot.manifest.jsonlSHA256,
           existing.fragmentCount == snapshot.fragments.count {
            return .upToDate
        }
        let manifest = snapshot.manifest
        try db.transaction {
            try db.run("DELETE FROM prompt_fragment_term")
            try db.run("DELETE FROM prompt_fragment")
            let insertFragment = try db.prepare("""
                INSERT INTO prompt_fragment
                    (id, file, category, topic, name, description, cc_version,
                     body, byte_size, is_template)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            let insertTerm = try db.prepare("""
                INSERT INTO prompt_fragment_term (term, fragment_id, weight)
                VALUES (?, ?, ?)
                """)
            for fragment in snapshot.fragments {
                try insertFragment.run(
                    fragment.id, fragment.file, fragment.category, fragment.topic,
                    fragment.name, fragment.description, fragment.ccVersion,
                    fragment.body, Int64(fragment.bytes), fragment.isTemplate ? 1 : 0)
                for term in termWeights(for: fragment) {
                    try insertTerm.run(term.term, fragment.id, Int64(term.weight))
                }
            }
            let importedAt = Int64(Date().timeIntervalSince1970)
            try db.run("DELETE FROM prompt_archive_meta")
            try db.run("""
                INSERT INTO prompt_archive_meta
                    (id, source_url, commit_sha, bundle_sha256, license,
                     license_notice, fragment_count, imported_at)
                VALUES (1, ?, ?, ?, ?, ?, ?, ?)
                """, [manifest.source, manifest.commit, manifest.jsonlSHA256,
                      manifest.license, manifest.licenseNotice,
                      Int64(manifest.fragmentCount), importedAt])
        }
        return .imported(count: snapshot.fragments.count)
    }

    // MARK: - Reads

    /// Метаданные импортированного снапшота; nil — импорта ещё не было.
    /// - Input: `db` — Connection
    /// - Output: Meta?
    /// - What: Метаданные импортированного снапшота; nil — импорта ещё не было.
    /// - Dependencies: `Connection`, `Meta`, `SQLiteSafeQuery.rows`, `SELECT`, `FROM`, `WHERE`
    package static func meta(_ db: Connection) throws -> Meta? {
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT commit_sha, bundle_sha256, license, fragment_count, imported_at
            FROM prompt_archive_meta WHERE id = 1
            """))
        guard let row = rows.first,
              let commit = row[0] as? String,
              let sha = row[1] as? String else { return nil }
        let license = (row[2] as? String) ?? ""
        let count = (row[3] as? Int64).map(Int.init) ?? Int((row[3] as? Int) ?? 0)
        let imported = (row[4] as? Int64).map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? .distantPast
        return Meta(commitSHA: commit, bundleSHA256: sha, license: license,
                    fragmentCount: count, importedAt: imported)
    }

    /// Число фрагментов в архиве (0 — импорта не было).
    /// - Input: `db` — Connection
    /// - Output: Int
    /// - What: Число фрагментов в архиве (0 — импорта не было).
    /// - Dependencies: `Connection`, `SQLiteSafeQuery.rows`, `SELECT`, `COUNT`, `FROM`
    package static func fragmentCount(_ db: Connection) throws -> Int {
        let rows = try SQLiteSafeQuery.rows(db.prepare("SELECT COUNT(*) FROM prompt_fragment"))
        guard let value = rows.first?[0] else { return 0 }
        return (value as? Int64).map(Int.init) ?? (value as? Int) ?? 0
    }

    /// Фрагмент по id; порядок результата соответствует `ids`.
    /// - Input: `ids` — [String], `db` — Connection
    /// - Output: [PromptFragment]
    /// - What: Фрагмент по id; порядок результата соответствует `ids`.
    /// - Dependencies: `Connection`, `PromptFragment`, `SQLiteSafeQuery.rows`, `SELECT`, `FROM`, `WHERE`
    package static func fragments(ids: [String], from db: Connection,
                                  maximumBodyBytes: Int? = nil) throws -> [PromptFragment] {
        guard !ids.isEmpty, maximumBodyBytes.map({ $0 > 0 }) ?? true else { return [] }
        let placeholders = ids.map { _ in "?" }.joined(separator: ",")
        var values: [Binding?] = ids.map { $0 }
        let bounded = maximumBodyBytes.map { limit -> String in
            values.append(Int64(limit))
            return " AND typeof(body)='text' AND length(CAST(body AS BLOB))<=?"
        } ?? ""
        let rows = try SQLiteSafeQuery.rows(db.prepare(
            "SELECT id, file, category, topic, name, description, cc_version, body, is_template FROM prompt_fragment WHERE id IN (\(placeholders))\(bounded)",
            values))
        var byID: [String: PromptFragment] = [:]
        for row in rows { byID[row.string(0)] = fragment(from: row) }
        return ids.compactMap { byID[$0] }
    }

    /// Id всех фрагментов (реестр проверки обходит их по одному).
    /// - Input: `db` — Connection
    /// - Output: [String]
    /// - What: Id всех фрагментов (реестр проверки обходит их по одному).
    /// - Dependencies: `Connection`, `SQLiteSafeQuery.rows`, `SELECT`, `FROM`, `ORDER`, `BY`
    package static func allIDs(_ db: Connection) throws -> [String] {
        let rows = try SQLiteSafeQuery.rows(db.prepare("SELECT id FROM prompt_fragment ORDER BY id"))
        return rows.compactMap { $0[0] as? String }
    }

    /// Поиск фрагментов по термам запроса, по убыванию суммы весов.
    ///
    /// - Input: `rawQuery` — сырой текст (токенизируется тем же правилом,
    ///   что и импорт); `limit` — максимум строк; `within` — необязательный
    ///   фильтр по id (выборка только из разрешённых реестром).
    /// - Input: `rawQuery` — String, `limit` — Int, `ids` — Set<String>?, `db` — Connection
    /// - Output: [SearchHit]
    /// - What: Поиск фрагментов по термам запроса, по убыванию суммы весов.
    /// - Dependencies: `Connection`, `SearchHit`, `SELECT`, `SUM`, `AS`, `FROM`
    package static func search(_ rawQuery: String, limit: Int, within ids: Set<String>? = nil,
                       db: Connection) throws -> [SearchHit] {
        let queryTerms = Array(Set(tokenize(rawQuery))).prefix(16)
        guard !queryTerms.isEmpty, limit > 0 else { return [] }
        var sql = "SELECT fragment_id, SUM(weight) AS score FROM prompt_fragment_term WHERE term IN (\(queryTerms.map { _ in "?" }.joined(separator: ",")))"
        var params: [Binding?] = queryTerms.map { $0 }
        if let ids, !ids.isEmpty {
            sql += " AND fragment_id IN (\(ids.map { _ in "?" }.joined(separator: ",")))"
            params.append(contentsOf: ids.map { $0 })
        }
        sql += " GROUP BY fragment_id ORDER BY score DESC, fragment_id LIMIT ?"
        params.append(Int64(limit))
        let rows = try SQLiteSafeQuery.rows(db.prepare(sql, params))
        return rows.compactMap { row in
            guard let id = row[0] as? String else { return nil }
            let score = (row[1] as? Int64).map(Int.init) ?? Int((row[1] as? Int) ?? 0)
            return SearchHit(id: id, score: score)
        }
    }

    // MARK: - Internals

    /// - Input: `row` — строка результата.
    /// - Output: `PromptFragment`.
    /// - What: раскладывает колонки строки в поля фрагмента.
    /// - Dependencies: `PromptFragment`.
    private static func fragment(from row: [Binding?]) -> PromptFragment {
        PromptFragment(
            id: row.string(0),
            file: row.string(1),
            category: row.string(2),
            topic: row.string(3),
            name: row.string(4),
            description: row.string(5),
            ccVersion: row.string(6),
            meta: [:],
            sha256: "",
            body: row.string(7))
    }

    /// Токены документа с весами по полю: id/имя весят больше описания,
    /// описание — больше тела. Повторы в одном поле не суммируются.
    /// - Input: `fragment` — PromptFragment
    /// - Output: [(term: String, weight: Int)]
    /// - What: Токены документа с весами по полю: id/имя весят больше описания, описание — больше тела. Повторы в одном поле не суммируются.
    /// - Dependencies: `PromptFragment`
    package static func termWeights(for fragment: PromptFragment) -> [(term: String, weight: Int)] {
        var weights: [String: Int] = [:]
        /// - Input: `text`; `weight`.
        /// - Output: нет.
        /// - What: добавляет токены текста с весом, не понижая уже больший вес.
        /// - Dependencies: `tokenize`, `weights`.
        func add(_ text: String, _ weight: Int) {
            for term in Set(tokenize(text)) where weights[term] ?? 0 < weight {
                weights[term] = weight
            }
        }
        add(fragment.id.replacingOccurrences(of: "-", with: " "), 6)
        add(fragment.name, 4)
        add(fragment.description, 2)
        add(fragment.body, 1)
        return weights.map { ($0.key, $0.value) }.sorted { $0.term < $1.term }
    }

    /// Токенизация: буквы и цифры в нижнем регистре; короткие слова и
    /// стоп-слова отбрасываются. Русский и английский алфавиты поддерживаются
    /// через `isLetter`.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Токенизация: буквы и цифры в нижнем регистре; короткие слова и стоп-слова отбрасываются. Русский и английский алфавиты поддерживаются через `isLetter`.
    /// - Dependencies: нет
    package static func tokenize(_ text: String) -> [String] {
        var terms: [String] = []
        var current = ""
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                if current.count >= 3, !stopwords.contains(current) { terms.append(current) }
                current = ""
            }
        }
        if current.count >= 3, !stopwords.contains(current) { terms.append(current) }
        return terms
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "any", "can",
        "her", "was", "one", "our", "out", "day", "get", "has", "him", "his",
        "how", "its", "may", "new", "now", "old", "see", "two", "who", "did",
        "let", "put", "say", "she", "too", "use", "that", "this",
        "with", "have", "from", "they", "will", "would", "there", "their", "what",
        "about", "which", "when", "them", "then", "than", "into", "your", "some",
        "только", "также", "этом", "быть", "если", "или", "для", "это", "как",
        "что", "его", "она", "они", "был", "все", "когда", "для", "под"
    ]
}

private extension Array where Element == Binding? {
    /// - Input: `index`.
    /// - Output: строка из строки-результата или "".
    /// - What: безопасно достаёт колонку по индексу.
    /// - Dependencies: нет.
    func string(_ index: Int) -> String {
        guard index >= 0, index < count else { return "" }
        return self[index] as? String ?? ""
    }
}
