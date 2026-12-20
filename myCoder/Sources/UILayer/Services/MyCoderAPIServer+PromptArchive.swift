import Foundation

import MyCoderCore
import MyCoderStorage
/// `GET /api/prompt-archive` — диагностика архива промптов Claude Code.
///
/// Параметры (query string):
/// - без параметров → статус импорта (ready/fragments/meta/allowed);
/// - `q=<текст>` → до 20 фрагментов в ранжированном порядке, с вердиктом реестра;
/// - `id=<fragment-id>` → полный фрагмент с вердиктом (архив — локальные данные).
extension MyCoderAPIServer {
    /// - Input: `query` — query string запроса (`q`, `id` или пусто).
    /// - Output: HTTP-ответ с JSON статуса, поиска или фрагмента.
    /// - What: маршрутизирует `GET /api/prompt-archive`: поиск по `q`, выдача
    ///   по `id`, иначе статус импорта и белый список.
    /// - Dependencies: `PromptArchiveService`, `PromptArchiveReview`,
    ///   `Self.mainRead`.
    package func handlePromptArchive(query: String) async -> String {
        await Self.mainRead {
            let items = Self.parseQueryItems(query)
            if let queryText = items["q"], !queryText.trimmingCharacters(in: .whitespaces).isEmpty {
                return self.promptArchiveSearch(queryText.trimmingCharacters(in: .whitespaces))
            }
            if let id = items["id"], !id.trimmingCharacters(in: .whitespaces).isEmpty {
                return self.promptArchiveFetch(id.trimmingCharacters(in: .whitespaces))
            }
            guard let archive = self.currentAppState()?.environment.promptArchive else {
                return self.jsonResponse(["error": "app not ready"])
            }
            var result = archive.status()
            result["allowedIDs"] = PromptArchiveReview.allowedIDsOrdered
            return self.jsonResponse(result)
        }
    }

    /// - Input: `query` — поисковая строка.
    /// - Output: HTTP-ответ с ранжированными фрагментами и вердиктами реестра.
    /// - What: до 20 результатов полнотекстового поиска по архиву; отсутствие
    ///   БД — 503, ошибка чтения — 500, мусор не выдумывается.
    /// - Dependencies: `PromptArchiveStore`, `DatabaseManager.shared`.
    private func promptArchiveSearch(_ query: String) -> String {
        guard let connection = DatabaseManager.shared.db else {
            return Self.errorResponse(503, "database is not available")
        }
        do {
            let allowed = Set(PromptArchiveReview.allowedIDsOrdered)
            let hits = try PromptArchiveStore.search(query, limit: 20, db: connection)
            let fragments = try PromptArchiveStore.fragments(ids: hits.map(\.id), from: connection)
            let scoreByID = Dictionary(uniqueKeysWithValues: hits.map { ($0.id, $0.score) })
            let rows: [[String: Any]] = fragments.map { fragment in
                let verdict = PromptArchiveReview.verdict(id: fragment.id, fragment: fragment)
                return [
                    "id": fragment.id,
                    "name": fragment.name,
                    "category": fragment.category,
                    "bytes": fragment.bytes,
                    "score": scoreByID[fragment.id] ?? 0,
                    "allowed": allowed.contains(fragment.id),
                    "verdict": verdict.label
                ]
            }
            return jsonResponse(["query": query, "count": rows.count, "results": rows])
        } catch {
            return Self.errorResponse(500, String(describing: error))
        }
    }

    /// - Input: `id` — идентификатор фрагмента.
    /// - Output: HTTP-ответ с полным фрагментом и вердиктом; 404, если нет.
    /// - What: выдаёт тело фрагмента как есть (архив — локальные данные).
    /// - Dependencies: `PromptArchiveStore`, `PromptArchiveReview`.
    private func promptArchiveFetch(_ id: String) -> String {
        guard let connection = DatabaseManager.shared.db else {
            return Self.errorResponse(503, "database is not available")
        }
        do {
            guard let fragment = try PromptArchiveStore.fragments(ids: [id], from: connection).first else {
                return Self.errorResponse(404, "fragment not found")
            }
            let verdict = PromptArchiveReview.verdict(id: fragment.id, fragment: fragment)
            var payload: [String: Any] = [
                "id": fragment.id,
                "file": fragment.file,
                "category": fragment.category,
                "topic": fragment.topic,
                "name": fragment.name,
                "description": fragment.description,
                "ccVersion": fragment.ccVersion,
                "bytes": fragment.bytes,
                "isTemplate": fragment.isTemplate,
                "verdict": verdict.label,
                "body": fragment.body
            ]
            if let reason = PromptArchiveReview.reason(for: verdict) {
                payload["reason"] = reason
            }
            return jsonResponse(payload)
        } catch {
            return Self.errorResponse(500, String(describing: error))
        }
    }

    /// - Input: `query` — query string без вопросительного знака.
    /// - Output: словарь ключ→значение с percent-decoding.
    /// - What: разбирает пары `k=v`; пара без `=` пропускается.
    /// - Dependencies: Foundation (`removingPercentEncoding`).
    private static func parseQueryItems(_ query: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<eq]).removingPercentEncoding ?? String(pair[..<eq])
            let value = String(pair[pair.index(after: eq)...]).removingPercentEncoding ?? String(pair[pair.index(after: eq)...])
            result[key] = value
        }
        return result
    }

    /// - Input: HTTP `code` и текст ошибки.
    /// - Output: HTTP-ответ `{"error": …}` с экранированным сообщением.
    /// - What: единый вид ошибки для маршрутов архива.
    /// - Dependencies: таблица reason-фраз внутри функции.
    private static func errorResponse(_ code: Int, _ message: String) -> String {
        let reasons: [Int: String] = [400: "Bad Request", 404: "Not Found", 500: "Internal Server Error", 503: "Service Unavailable"]
        let reason = reasons[code] ?? "Error"
        let escaped = message
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\n\r\n{\"error\":\"\(escaped)\"}"
    }
}
