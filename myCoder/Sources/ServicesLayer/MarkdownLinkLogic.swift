import Foundation

import MyCoderCore
import MyCoderStorage
/// Назначение markdown-ссылки: веб-URL, локальный путь или неподдерживаемая
/// схема. Локальные пути (относительные к корню проекта, абсолютные, `~/`,
/// `file://`) рендерятся как ссылки с открытием через меню файла; веб-URL
/// открываются в браузере; остальное показывается как текст.
package enum MarkdownLinkKind: Equatable {
    case web(URL)
    case file(String)
    case unsupported
}

package enum MarkdownLinkLogic {

    /// Классифицирует содержимое `(…)` markdown-ссылки.
    /// - Input: `destination` — String
    /// - Output: MarkdownLinkKind
    /// - What: Классифицирует содержимое `(…)` markdown-ссылки.
    /// - Dependencies: `MarkdownLinkKind`
    package static func kind(for destination: String) -> MarkdownLinkKind {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unsupported }
        let lowered = trimmed.lowercased()

        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            if let url = URL(string: trimmed), url.host != nil {
                return .web(url)
            }
            return .unsupported
        }

        // Ссылка своей схемы `mycoder-file:/путь` — локальный путь чата.
        let chatSchemePrefix = ChatFileLinkLogic.scheme + ":"
        if lowered.hasPrefix(chatSchemePrefix) {
            if let path = ChatFileLinkLogic.path(fromSchemePrefixedToken: trimmed) {
                return .file(path)
            }
            return .unsupported
        }

        var candidate = trimmed
        if lowered.hasPrefix("file://") {
            candidate = String(candidate.dropFirst(7))
            guard !candidate.isEmpty else { return .unsupported }
        }

        // Любая другая схема (`ftp://`, `mailto:`, `ssh://`, `tel:` и т.п.)
        // не является ни веб-URL, ни локальным путём. Имена файлов с
        // двоеточием на macOS невозможны, поэтому отсечение безопасно.
        let schemePattern = #"^[A-Za-z][A-Za-z0-9+.-]*:"#
        if candidate.range(of: schemePattern, options: .regularExpression) != nil {
            return .unsupported
        }

        if candidate.hasPrefix("/") || candidate.hasPrefix("./") || candidate.hasPrefix("../")
            || candidate.hasPrefix("~") || candidate.contains("/") {
            return .file(candidate)
        }
        if ChatFileOpenLogic.looksLikeFilePath(candidate) {
            return .file(candidate)
        }
        return .unsupported
    }

    /// Резолвит локальное назначение в абсолютный путь существующего
    /// файла/папки (nil, если файла нет или путь вне проекта).
    ///
    /// S11: резолвится уже очищенный путь из `kind(for:)` — раньше сюда шла
    /// исходная строка со схемой (`mycoder-file:/…`, `file://…`), и такая
    /// ссылка не находила файл.
    /// - Input: `destination` — String, `projectRoot` — String?
    /// - Output: String?
    /// - What: Резолвит локальное назначение в абсолютный путь существующего файла/папки (nil, если файла нет или путь вне проекта).
    /// - Dependencies: `ChatFileOpenLogic.resolveFilePath`
    package static func resolveFile(_ destination: String, projectRoot: String?) -> String? {
        guard case .file(let path) = kind(for: destination) else { return nil }
        let plain = path.removingPercentEncoding ?? path
        return ChatFileOpenLogic.resolveFilePath(plain, projectRoot: projectRoot)
    }
}
