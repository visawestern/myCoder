import Foundation

/// Виртуальная папка режима плана (owner 2026-12-08).
///
/// В plan-режиме модель не пишет файлы проекта на диск, но подробный план
/// иногда удобнее вести как файлы. Для этого у каждого чата есть своя
/// in-memory временная «папка» с префиксом `plan://`: write/edit/read/
/// list/grep/glob по таким путям работают с памятью процесса, на диск
/// ничего не пишется, а shell-исполнение виртуальных файлов запрещено
/// (их нет на диске — запускать нечего; политика и executor отклоняют
/// `plan://` в командах).
package enum PlanWorkspacePath {
    package static let scheme = "plan://"

    /// - Input: path string.
    /// - Output: true when the path starts with plan:// after trimming.
    /// - What: recognizes virtual plan-workspace paths without touching the filesystem.
    /// - Dependencies: none.
    package static func isVirtual(_ path: String) -> Bool {
        path.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(scheme)
    }

    /// Нормализованный относительный путь внутри виртуальной папки.
    /// `nil` — путь не виртуальный или пытается выйти за корень
    /// (`..` без пары, абсолютный остаток после схемы).
    /// - Input: path string.
    /// - Output: normalized relative path inside the virtual folder, or nil when invalid/escaping.
    /// - What: strips the plan:// scheme and resolves . / .. segments lexically, rejecting escapes above the root.
    /// - Dependencies: none.
    package static func relativePath(from path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(scheme) else { return nil }
        let rest = String(trimmed.dropFirst(scheme.count))
        guard !rest.hasPrefix("/") else { return nil }
        var stack: [String] = []
        for segment in rest.split(separator: "/", omittingEmptySubsequences: false) {
            switch segment {
            case "", ".":
                continue
            case "..":
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            default:
                stack.append(String(segment))
            }
        }
        return stack.joined(separator: "/")
    }

    /// - Input: model path and the same captured project root used by the tool executor.
    /// - Output: relative virtual workspace path, or nil if it cannot be mapped.
    /// - What: shares Plan redirection between the actual writer and the timeline's display path.
    /// - Dependencies: `relativePath(from:)`, `WebToolProtocolEmulator.resolvedPath`.
    package static func redirectedRelativePath(from path: String, projectRoot: String) -> String? {
        if isVirtual(path) {
            return relativePath(from: path)
        }
        if path.hasPrefix("/") {
            let root = WebToolProtocolEmulator.resolvedPath(projectRoot)
            // Compare both paths in the same namespace, including Darwin's
            // /var alias and symlinks above a not-yet-created destination.
            let standardized = WebToolProtocolEmulator.resolvedPath(path)
            guard standardized == root || standardized.hasPrefix(root + "/") else { return nil }
            let rel = standardized == root ? "" : String(standardized.dropFirst(root.count + 1))
            return relativePath(from: scheme + rel)
        }
        return relativePath(from: scheme + path)
    }

    /// True для валидного виртуального пути именно к файлу (не к корню).
    /// - Input: path string.
    /// - Output: true for a valid plan:// path naming a file (not the folder root).
    /// - What: combines relativePath validation with a non-empty result.
    /// - Dependencies: PlanWorkspacePath.relativePath.
    package static func isVirtualFile(_ path: String) -> Bool {
        guard let rel = relativePath(from: path) else { return false }
        return !rel.isEmpty
    }
}

package enum PlanWorkspaceError: Error, Equatable {
    case escapesRoot(String)
    case emptyPath
    case fileTooLarge(path: String, limit: Int)
    case tooManyFiles(limit: Int)
    case totalTooLarge(limit: Int)
    case notFound(String)
    case emptyOldText(String)
    case unchanged(String)
    case oldNotFound(String)
    case oldNotUnique(String, Int)
    case invalidRegex(String)

    package var message: String {
        switch self {
        case .escapesRoot(let p):
            return "invalid plan workspace path \(p): escapes the virtual plan folder root"
        case .emptyPath:
            return "plan workspace path is empty (plan:// alone denotes the folder, not a file)"
        case .fileTooLarge(let p, let limit):
            return "plan workspace file \(p) exceeds the \(limit)-character memory limit"
        case .tooManyFiles(let limit):
            return "plan workspace already holds the maximum of \(limit) files for this chat"
        case .totalTooLarge(let limit):
            return "plan workspace exceeds the \(limit)-character total memory limit for this chat"
        case .notFound(let p):
            return "cannot read \(p): no such virtual plan file in this chat"
        case .emptyOldText(let p):
            return "'old' is empty — nothing to match in \(p)"
        case .unchanged(let p):
            return "no changes to apply: 'old' and 'new' are identical in \(p)"
        case .oldNotFound(let p):
            return "'old' text not found in \(p). Read the virtual plan file with plan:// path and copy the exact current text."
        case .oldNotUnique(let p, let count):
            return "'old' matches \(count) places in \(p). Include more surrounding context so the replacement targets exactly one place."
        case .invalidRegex(let pattern):
            return "invalid regex pattern: \(pattern)"
        }
    }
}

/// In-memory хранилище виртуальных plan-файлов, изолированное по чатам.
///
/// - Input: sessionID чата и относительные пути без схемы.
/// - Output: содержимое/списки/ошибки `PlanWorkspaceError`.
/// - What: держит файлы только в памяти процесса (без диска), с жёсткими
///   границами на размер файла, число файлов и общий объём на чат;
///   старые чаты вытесняются при превышении числа сессий.
/// - Dependencies: только Foundation; запись — actor, без дисковой проекции.
package actor PlanWorkspaceStore {

    package static let maxFileCharacters = 1_000_000
    package static let maxFilesPerChat = 200
    package static let maxTotalCharactersPerChat = 5_000_000
    package static let maxSessions = 64

    private var filesBySession: [String: [String: String]] = [:]
    private var sessionOrder: [String] = []

    /// Одна память плана на `AppEnvironment` (книга, п. 3.4); тест создаёт свою.
    package init() {}

    /// - Input: session id.
    /// - Output: none (mutates the store).
    /// - What: marks the session most-recently-used and evicts oldest sessions beyond the cap; lazily creates its file map.
    /// - Dependencies: store dictionaries.
    private func touchSession(_ sessionID: String) {
        sessionOrder.removeAll { $0 == sessionID }
        sessionOrder.append(sessionID)
        while sessionOrder.count > Self.maxSessions {
            let evicted = sessionOrder.removeFirst()
            filesBySession.removeValue(forKey: evicted)
        }
        if filesBySession[sessionID] == nil { filesBySession[sessionID] = [:] }
    }

    /// Записать/перезаписать виртуальный файл. Возвращает длину содержимого.
    @discardableResult
    /// - Input: session id, relative path, full content.
    /// - Output: stored character count; PlanWorkspaceError on limit/empty violations.
    /// - What: stores the file in memory only, enforcing per-file, per-chat and count caps before mutating.
    /// - Dependencies: PlanWorkspaceError.
    package func write(sessionID: String, relativePath: String, content: String) throws -> Int {
        guard !relativePath.isEmpty else { throw PlanWorkspaceError.emptyPath }
        guard content.count <= Self.maxFileCharacters else {
            throw PlanWorkspaceError.fileTooLarge(path: relativePath, limit: Self.maxFileCharacters)
        }
        touchSession(sessionID)
        var files = filesBySession[sessionID] ?? [:]
        if files[relativePath] == nil, files.count >= Self.maxFilesPerChat {
            throw PlanWorkspaceError.tooManyFiles(limit: Self.maxFilesPerChat)
        }
        let replacing = files[relativePath]?.count ?? 0
        let total = files.values.reduce(0) { $0 + $1.count } - replacing + content.count
        guard total <= Self.maxTotalCharactersPerChat else {
            throw PlanWorkspaceError.totalTooLarge(limit: Self.maxTotalCharactersPerChat)
        }
        files[relativePath] = content
        filesBySession[sessionID] = files
        return content.count
    }

    /// - Input: session id and relative path.
    /// - Output: file content; PlanWorkspaceError.notFound when absent.
    /// - What: returns the in-memory content for this chat only.
    /// - Dependencies: PlanWorkspaceError.
    package func read(sessionID: String, relativePath: String) throws -> String {
        guard let content = filesBySession[sessionID]?[relativePath] else {
            throw PlanWorkspaceError.notFound(relativePath)
        }
        return content
    }

    /// Точная уникальная замена — та же семантика, что у реального edit_file.
    @discardableResult
    /// - Input: session id, relative path, old and new text.
    /// - Output: new character count; specific PlanWorkspaceError for empty/ambiguous/missing old.
    /// - What: replaces exactly one occurrence, mirroring real edit_file semantics.
    /// - Dependencies: PlanWorkspaceError.
    package func edit(sessionID: String, relativePath: String, old: String, new: String) throws -> Int {
        guard let content = filesBySession[sessionID]?[relativePath] else {
            throw PlanWorkspaceError.notFound(relativePath)
        }
        guard !old.isEmpty else { throw PlanWorkspaceError.emptyOldText(relativePath) }
        guard old != new else { throw PlanWorkspaceError.unchanged(relativePath) }
        let occurrences = content.components(separatedBy: old).count - 1
        guard occurrences > 0 else { throw PlanWorkspaceError.oldNotFound(relativePath) }
        guard occurrences == 1 else { throw PlanWorkspaceError.oldNotUnique(relativePath, occurrences) }
        let updated = content.replacingOccurrences(of: old, with: new)
        guard updated.count <= Self.maxFileCharacters else {
            throw PlanWorkspaceError.fileTooLarge(path: relativePath, limit: Self.maxFileCharacters)
        }
        filesBySession[sessionID]?[relativePath] = updated
        return updated.count
    }

    /// Файлы под префиксом (`""` — весь виртуальный воркспейс чата).
    /// - Input: session id and folder prefix (empty = root).
    /// - Output: sorted relative file paths under the prefix.
    /// - What: filters this chat's in-memory keys by folder prefix.
    /// - Dependencies: none.
    package func list(sessionID: String, prefix: String) -> [String] {
        let files = filesBySession[sessionID] ?? [:]
        let base = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return files.keys.filter {
            base.isEmpty || $0 == base || $0.hasPrefix(base + "/")
        }.sorted()
    }

    /// Прямые потомки папки внутри виртуального воркспейса (имена без префикса).
    /// - Input: session id and folder prefix.
    /// - Output: sorted immediate child names (files and subfolders).
    /// - What: derives list_dir-style entries from stored file paths.
    /// - Dependencies: list(sessionID:prefix:).
    package func children(sessionID: String, prefix: String) -> [String] {
        let base = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        var names = Set<String>()
        for path in list(sessionID: sessionID, prefix: base) {
            let rest = base.isEmpty ? path : String(path.dropFirst(base.count + 1))
            guard !rest.isEmpty else { continue }
            names.insert(String(rest.split(separator: "/").first ?? ""))
        }
        names.remove("")
        return names.sorted()
    }

    /// Поиск по виртуальным файлам в том же формате `path:line: text`, что
    /// у реального grep (лимит 100 совпадений с явной пометкой обрезки).
    /// - Input: session id, folder prefix, regex pattern.
    /// - Output: hit lines in path:line:text form, (no matches), or PlanWorkspaceError.invalidRegex.
    /// - What: scans this chat's virtual files with the same 100-hit cap as disk grep.
    /// - Dependencies: NSRegularExpression.
    package func grep(sessionID: String, prefix: String, pattern: String) throws -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw PlanWorkspaceError.invalidRegex(pattern)
        }
        var hits: [String] = []
        for rel in list(sessionID: sessionID, prefix: prefix) {
            guard let content = filesBySession[sessionID]?[rel] else { continue }
            for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let s = String(line)
                if regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                    if hits.count >= 100 {
                        hits.append("⚠️ Truncated: showing first 100 matches")
                        return hits.joined(separator: "\n")
                    }
                    hits.append("plan://\(rel):\(i + 1): \(s.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        return hits.isEmpty ? "(no matches)" : hits.joined(separator: "\n")
    }

    /// - Input: session id and relative path.
    /// - Output: true when this chat has a virtual file at the path.
    /// - What: membership check used by read/list overlays in plan mode.
    /// - Dependencies: none.
    package func exists(sessionID: String, relativePath: String) -> Bool {
        filesBySession[sessionID]?[relativePath] != nil
    }

    /// Сбросить виртуальный воркспейс чата (например, при удалении чата).
    /// - Input: session id.
    /// - Output: none.
    /// - What: drops the chat's whole virtual workspace from memory.
    /// - Dependencies: store dictionaries.
    package func clear(sessionID: String) {
        filesBySession.removeValue(forKey: sessionID)
        sessionOrder.removeAll { $0 == sessionID }
    }
}
