import Foundation

import MyCoderCore

/// Нормализация путей результатов хода (книга, п. 7.4): один файл — одна
/// строка блока, как бы модель ни записала путь.
extension TurnArtifactsLogic {

    /// - Input: путь из вызова, корень проекта и признак старого формата с обрамляющими кавычками.
    /// - Output: путь от корня проекта, абсолютный путь вне проекта или nil
    ///   (пусто, виртуальный plan://, сам корень).
    /// - What: снимает обрамляющие кавычки, разворачивает `file://` с
    ///   %-кодированием, приводит кириллицу к NFC (macOS отдаёт имена в NFD),
    ///   убирает `.`/`..`/двойные слэши, абсолютный путь внутри проекта делает
    ///   относительным.
    /// - Dependencies: `unquoted`, `fileURLPath`, `collapsedComponents`,
    ///   `PlanWorkspacePath.isVirtual`.
    package static func normalizedPath(_ raw: String, projectRoot: String,
                                       stripLegacyQuotes: Bool = true) -> String? {
        // Shell tokens already have their syntactic quotes removed. Any remaining quotes
        // and spaces are part of the filename, not another wrapper.
        var text = stripLegacyQuotes ? unquoted(raw) : raw
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.utf8.contains(0), !PlanWorkspacePath.isVirtual(text) else { return nil }
        if text.lowercased().hasPrefix("file://") { text = fileURLPath(text) }
        text = text.precomposedStringWithCanonicalMapping
        let components = collapsedComponents(text)
        guard !components.isEmpty else { return nil }
        guard text.hasPrefix("/") else { return components.joined(separator: "/") }
        let absolute = "/" + components.joined(separator: "/")
        let root = projectRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        guard root.hasPrefix("/") else { return absolute }
        let rootPath = "/" + collapsedComponents(root).joined(separator: "/")
        guard absolute != rootPath else { return nil }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        return absolute.hasPrefix(prefix) ? String(absolute.dropFirst(prefix.count)) : absolute
    }

    /// - Input: путь.
    /// - Output: компоненты без пустых и `.`; `..` снимает предыдущий
    ///   компонент (у абсолютного пути выше корня не поднимается).
    /// - What: чистая нормализация без обращения к диску.
    /// - Dependencies: нет.
    static func collapsedComponents(_ path: String) -> [String] {
        let isAbsolute = path.hasPrefix("/")
        var stack: [String] = []
        for component in path.split(separator: "/") {
            if component == "." { continue }
            if component == ".." {
                if let last = stack.last, last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
                continue
            }
            stack.append(String(component))
        }
        return stack
    }

    /// - Input: путь, возможно в кавычках.
    /// - Output: путь без одной пары обрамляющих кавычек.
    /// - What: модели пишут `"my file.html"` в значение пути; кавычки
    ///   внутри пути не трогаются.
    /// - Dependencies: нет.
    static func unquoted(_ text: String) -> String {
        guard text.count >= 2, let first = text.first, first == text.last,
              first == "\"" || first == "'" || first == "`" else { return text }
        let inner = text.dropFirst().dropLast()
        guard !inner.contains(first) else { return text }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// - Input: строка `file://…`.
    /// - Output: путь файла с раскодированными `%20`, `%D0%…`.
    /// - What: сначала `URL`, при отказе — ручное снятие схемы и
    ///   %-декодирование.
    /// - Dependencies: `URL`.
    static func fileURLPath(_ text: String) -> String {
        if let url = URL(string: text), url.isFileURL, !url.path.isEmpty {
            return url.path
        }
        let rest = String(text.dropFirst("file://".count))
        return rest.removingPercentEncoding ?? rest
    }
}
