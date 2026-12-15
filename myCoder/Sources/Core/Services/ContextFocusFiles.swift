import Foundation

/// Файлы, с которыми чат уже работал (читал или правил инструментами), —
/// лучший предсказатель того, что понадобится следующему ходу. На
/// «продолжай», «почини это», «а теперь тесты» лексический ранжир пуст или
/// случаен, а нужные файлы известны из прошлых вызовов инструментов.
/// Внутренняя модель видит их среди кандидатов и может выбрать; компилятор
/// вкладывает их, даже если модель-планировщик недоступна.
///
/// - Dependencies: `ContextBoard`.
package enum ContextFocusFiles {

    /// Сколько последних файлов чата считать фокусом. Больше — это уже не
    /// фокус, а шум, который вытесняет лексически точные кандидаты.
    package static let maxFiles = 4

    /// - Input: пути из аргументов инструментов (абсолютные или
    ///   относительные), самый свежий первым; доска индекса; корень проекта.
    /// - Output: пути в форме доски (относительно корня), только те, что
    ///   есть в индексе, без повторов, не больше `limit`.
    /// - What: приводит путь к форме индекса и отбрасывает всё, чего в
    ///   индексе нет (удалённые файлы, файлы вне проекта, каталоги).
    /// - Dependencies: нет.
    package static func boardPaths(_ paths: [String],
                                   board: ContextBoard,
                                   projectRoot: String,
                                   limit: Int = maxFiles) -> [String] {
        guard limit > 0, !paths.isEmpty else { return [] }
        let known = Set(board.entries.map(\.path))
        let root = projectRoot.isEmpty
            ? ""
            : URL(fileURLWithPath: projectRoot).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var result: [String] = []
        var seen = Set<String>()
        for raw in paths {
            var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            if path.hasPrefix("/") {
                let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
                guard !root.isEmpty, absolute.hasPrefix(prefix) else { continue }
                path = String(absolute.dropFirst(prefix.count))
            } else if path.hasPrefix("./") {
                path = String(path.dropFirst(2))
            }
            guard known.contains(path), seen.insert(path).inserted else { continue }
            result.append(path)
            if result.count >= limit { break }
        }
        return result
    }
}
