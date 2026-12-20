import Foundation

/// Разбор аргументов вызова для результатов хода (книга, п. 7.4): JSON из
/// истории, `ключ=значение` из живого чата и текст патча.
extension TurnArtifactsLogic {
    /// Ключи пути файла у разных семейств моделей.
    static let pathKeys = [
        "path", "file_path", "filepath", "file", "filename", "target_file", "notebook_path",
    ]
    /// Ключи текста патча.
    static let patchKeys = ["input", "patch", "patchtext", "patch_text", "diff"]
    /// Ключи shell-команды (как в `WebToolProtocolEmulator.normalizedArguments`).
    static let commandKeys = [
        "command", "cmd", "cmdline", "bash_command", "shell_command", "command_line", "script",
    ]
    /// Известные имена аргументов: только они разделяют пары `ключ=значение`,
    /// поэтому `content=<p class=x>` не рвётся на лишний ключ `class`.
    static let knownArgumentKeys: Set<String> = Set(pathKeys + patchKeys + commandKeys + [
        "content", "contents", "text", "old", "new", "old_string", "new_string",
        "oldstring", "newstring", "replace_all", "background", "description",
        "timeout", "limit", "offset", "pattern", "edits",
    ])

    /// Начало пары `ключ=значение` в строке аргументов.
    struct KeyValueBoundary {
        let key: String
        let start: String.Index
        let valueStart: String.Index
    }

    /// - Input: строка аргументов вызова (JSON из истории или `k=v` из живого
    ///   web-чата, где значения не экранированы).
    /// - Output: словарь аргументов (пустой, если разобрать нечего).
    /// - What: сначала JSON, затем пары `ключ=значение`; значение тянется до
    ///   следующего ключа, поэтому путь с пробелами остаётся целым.
    /// - Dependencies: `jsonObject`, `keyValueArguments`.
    package static func arguments(_ raw: String) -> [String: String] {
        if let data = raw.data(using: .utf8),
           let object = jsonObject(data) {
            var result: [String: String] = [:]
            for (key, value) in object {
                result[key] = value as? String ?? String(describing: value)
            }
            return result
        }
        return keyValueArguments(raw)
    }

    /// - Input: данные JSON.
    /// - Output: словарь или nil.
    /// - What: разбор с явной обработкой ошибки (книга 5.1).
    /// - Dependencies: `JSONSerialization`.
    static func jsonObject(_ data: Data) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            return nil
        }
    }

    /// - Input: строка `ключ=значение ключ=значение`.
    /// - Output: словарь; при повторе ключа остаётся первое значение.
    /// - What: границы пар — известные ключи после пробела или в начале;
    ///   если известных нет, годится любой идентификатор.
    /// - Dependencies: `keyValueBoundaries`.
    static func keyValueArguments(_ raw: String) -> [String: String] {
        let known = keyValueBoundaries(raw, knownOnly: true)
        let boundaries = known.isEmpty ? keyValueBoundaries(raw, knownOnly: false) : known
        var result: [String: String] = [:]
        for (offset, boundary) in boundaries.enumerated() {
            let end = offset + 1 < boundaries.count ? boundaries[offset + 1].start : raw.endIndex
            let value = raw[boundary.valueStart..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if result[boundary.key] == nil { result[boundary.key] = value }
        }
        return result
    }

    /// - Input: строка аргументов и режим «только известные ключи».
    /// - Output: начала пар в порядке появления.
    /// - What: ключ — идентификатор `[A-Za-z_][A-Za-z0-9_]*` сразу перед `=`,
    ///   стоящий в начале строки или после пробельного символа.
    /// - Dependencies: `knownArgumentKeys`.
    static func keyValueBoundaries(_ raw: String, knownOnly: Bool) -> [KeyValueBoundary] {
        var result: [KeyValueBoundary] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let atWordStart = index == raw.startIndex || raw[raw.index(before: index)].isWhitespace
            guard atWordStart, raw[index] == "_" || (raw[index].isASCII && raw[index].isLetter) else {
                index = raw.index(after: index)
                continue
            }
            var end = index
            while end < raw.endIndex, raw[end] == "_" || (raw[end].isASCII && (raw[end].isLetter || raw[end].isNumber)) {
                end = raw.index(after: end)
            }
            let key = String(raw[index..<end])
            if end < raw.endIndex, raw[end] == "=",
               !knownOnly || knownArgumentKeys.contains(key.lowercased()) {
                result.append(KeyValueBoundary(key: key, start: index, valueStart: raw.index(after: end)))
            }
            index = end
        }
        return result
    }

    /// - Input: аргументы и ключи-кандидаты по приоритету.
    /// - Output: первое непустое значение (ключи без учёта регистра) или nil.
    /// - What: `FILE_PATH` и `filePath` находятся так же, как `file_path`.
    /// - Dependencies: нет.
    static func firstValue(_ values: [String: String], keys: [String]) -> String? {
        let lowered = Dictionary(values.map { ($0.key.lowercased(), $0.value) },
                                 uniquingKeysWith: { first, _ in first })
        for key in keys {
            if let value = lowered[key],
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// - Input: текст патча (формат apply_patch или unified diff).
    /// - Output: пути добавленных и изменённых файлов в порядке появления.
    /// - What: `*** Add File:`, `*** Update File:`, `+++ b/…` (только вне
    ///   apply_patch); после
    ///   `*** Move to:` результат — новый путь, а не старый; `/dev/null`
    ///   (удаление) не файл-результат.
    /// - Dependencies: `value(after:in:)`.
    package static func patchPaths(_ patch: String) -> [String] {
        var paths: [String] = []
        // В формате apply_patch добавленные строки начинаются с `+`, и строка
        // «++ x» превратилась бы в «+++ x» — маркер unified diff там не ищем.
        let isApplyPatch = patch.contains("*** Begin Patch")
        for rawLine in patch.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if let path = value(after: "*** Add File: ", in: line)
                ?? value(after: "*** Update File: ", in: line) {
                paths.append(path)
            } else if let moved = value(after: "*** Move to: ", in: line) {
                if !paths.isEmpty { paths.removeLast() }
                paths.append(moved)
            } else if !isApplyPatch, let target = value(after: "+++ ", in: line) {
                let name = target.components(separatedBy: "\t")[0]
                guard name != "/dev/null" else { continue }
                paths.append(name.hasPrefix("b/") ? String(name.dropFirst(2)) : name)
            }
        }
        return paths
    }

    /// - Input: префикс и строка.
    /// - Output: непустой остаток строки после префикса или nil.
    /// - What: общий разбор маркеров патча.
    /// - Dependencies: нет.
    static func value(after prefix: String, in line: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }
}
