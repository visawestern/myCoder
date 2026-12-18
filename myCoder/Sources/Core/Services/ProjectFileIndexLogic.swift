import Foundation

/// Pure indexing decisions — what to index, what changed — independent of
/// FSEvents/SQLite which live in the app layer (plan Раздел 7 Блок 3).
package enum ProjectFileIndexLogic {
    /// Directories/patterns always excluded (plan Блок 3 п.23).
    package static let defaultExcludes: [String] = MyCoderPaths.defaultExcludes

    /// Max file size to index by default (plan Блок 3 п.30), bytes.
    package static let defaultMaxFileSize = 5 * 1024 * 1024

    /// Hard cap on records a single scan will index. A huge repo must not
    /// turn a first context build into an unbounded (~hours) scan on a
    /// loaded machine (user report 2026-10-30). Real projects rarely exceed
    /// this; the index stays complete enough for ranking.
    package static let defaultMaxIndexRecords = 30_000

    /// Hard cap on total bytes read during one scan. The record cap alone is
    /// not enough: a media-heavy repo can still read dozens of GB before
    /// hitting it, stalling the machine while the user works (observed:
    /// personalfairytales, 159 GB with a 141 GB `.voice-runtime`).
    package static let defaultMaxScanBytes = 400 * 1024 * 1024

    /// Maximum UTF-8 text retained per file for search, keeping snapshots bounded.
    package static let defaultSearchableTextMaxBytes = 512 * 1024

    /// Maximum UTF-8 text STORED per index record. The snapshot is decoded on
    /// every context build, so storing up to 512 KB of text per file makes a
    /// big repo's index hundreds of MB and seconds-long decodes (observed:
    /// 17.5k records → 122 MB JSON → minutes of JSONDecoder per send).
    /// Truncating to 96 KB keeps ranking/citations intact for the vast
    /// majority of files (a relevant line sits near the top) and shrinks the
    /// snapshot ~5x.
    package static let defaultIndexSearchableTextMaxBytes = 96 * 1024

    /// Whether a relative path should be excluded given exclude dir names and
    /// user gitignore-style patterns.
    /// - Input: `relativePath` — String, `excludes` — [String], `gitignorePatterns` — [String]
    /// - Output: Bool
    /// - What: Whether a relative path should be excluded given exclude dir names and user gitignore-style patterns.
    /// - Dependencies: нет
    package static func shouldExclude(relativePath: String,
                             excludes: [String] = defaultExcludes,
                             gitignorePatterns: [String] = []) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        // Exclude if any path component is an excluded directory name.
        if components.contains(where: { excludes.contains($0) }) { return true }
        // Simple gitignore matching: exact segment, or trailing-glob "dir/", or "*.ext".
        for pattern in gitignorePatterns {
            if matchesGitignore(relativePath: relativePath, pattern: pattern) { return true }
        }
        return false
    }

    /// - Input: относительный путь и строка gitignore-паттерна.
    /// - Output: true, если путь подходит под паттерн.
    /// - What: игнорирует пустые и `#`-паттерны, учитывает слэш каталога и компоненты пути.
    /// - Dependencies: нет.
    package static func matchesGitignore(relativePath: String, pattern: String) -> Bool {
        var p = pattern.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, !p.hasPrefix("#") else { return false }
        let isDirPattern = p.hasSuffix("/")
        if isDirPattern { p.removeLast() }
        let components = relativePath.split(separator: "/").map(String.init)
        if p.hasPrefix("*.") {
            let ext = String(p.dropFirst(1))   // ".ext"
            return relativePath.hasSuffix(ext)
        }
        // Match a path segment exactly (dir or file name).
        if isDirPattern {
            return components.contains(p)
        }
        return components.contains(p) || relativePath == p
    }

    /// Should a file be indexed given size limit and exclusion (plan Блок 3 п.30).
    /// - Input: `relativePath` — String, `size` — Int, `excludes` — [String], `gitignorePatterns` — [String], `maxFileSize` — Int
    /// - Output: Bool
    /// - What: Should a file be indexed given size limit and exclusion (plan Блок 3 п.30).
    /// - Dependencies: нет
    package static func shouldIndex(relativePath: String,
                           size: Int,
                           excludes: [String] = defaultExcludes,
                           gitignorePatterns: [String] = [],
                           maxFileSize: Int = defaultMaxFileSize) -> Bool {
        if size < 0 || size > maxFileSize { return false }
        if isSecretFile(relativePath: relativePath) { return false }
        if shouldExclude(relativePath: relativePath, excludes: excludes, gitignorePatterns: gitignorePatterns) {
            return false
        }
        return true
    }

    /// Files that hold credentials must never enter the project index: the
    /// index feeds the auto-context block that is sent to a model, so a
    /// `.env` excerpt would leak secrets to the provider.
    package static let secretFileNames: Set<String> = [
        ".env", ".netrc", ".npmrc", ".pypirc", ".git-credentials",
        ".htpasswd", ".pgpass", "credentials.json", "secrets.json", "secrets.yml",
        "id_rsa", "id_ed25519", "master.key"
    ]

    package static let secretExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "mobileprovision", "keystore", "jks"
    ]

    /// - Input: относительный путь.
    /// - Output: true для .env, известных секретных имён и расширений.
    /// - What: проверка по имени и расширению.
    /// - Dependencies: `secretFileNames`, `secretExtensions`.
    package static func isSecretFile(relativePath: String) -> Bool {
        let name = (relativePath as NSString).lastPathComponent.lowercased()
        if name.hasPrefix(".env") { return true }
        if secretFileNames.contains(name) { return true }
        let ext = (relativePath as NSString).pathExtension.lowercased()
        return secretExtensions.contains(ext)
    }

    /// Compute the incremental delta between the current index and freshly
    /// scanned files (plan Блок 3 п.26/п.27). Returns files to (re)index and to remove.
    package struct IndexDelta: Equatable {
        package var toUpsert: [FileIndexRecord]
        package var toRemove: [String]     // relative paths no longer present
    }

    /// Collapse malformed duplicate-path snapshots deterministically. The
    /// scanner normally emits unique paths, but persisted JSON can be edited or
    /// corrupted; the last record wins instead of trapping in Dictionary init.
    /// - Input: `records` — [FileIndexRecord]
    /// - Output: [String: FileIndexRecord]
    /// - What: Collapse malformed duplicate-path snapshots deterministically. The scanner normally emits unique paths, but persisted JSON can be edited or corrupted; the last record wins instead of trapping in Dictionary init.
    /// - Dependencies: `FileIndexRecord`
    package static func recordsByPath(_ records: [FileIndexRecord]) -> [String: FileIndexRecord] {
        var result: [String: FileIndexRecord] = [:]
        for record in records {
            result[record.path] = record
        }
        return result
    }

    /// - Input: текущие и отсканированные записи.
    /// - Output: дельта: добавления, обновления, удаления.
    /// - What: сравнивает по путям и собирает наборы на upsert и удаление.
    /// - Dependencies: `recordsByPath`, `IndexDelta`.
    package static func computeDelta(current: [FileIndexRecord], scanned: [FileIndexRecord]) -> IndexDelta {
        let currentByPath = recordsByPath(current)
        let scannedByPath = recordsByPath(scanned)

        var toUpsert: [FileIndexRecord] = []
        for path in scannedByPath.keys.sorted() {
            guard let file = scannedByPath[path] else { continue }
            if let existing = currentByPath[path] {
                // Re-index only if hash or mtime changed (plan Блок 3 п.26).
                if existing.hash != file.hash || existing.lastModified != file.lastModified {
                    toUpsert.append(file)
                }
            } else {
                toUpsert.append(file)
            }
        }
        // Removed = in current but not in scan (plan Блок 3 п.27).
        let toRemove = currentByPath.keys.filter { scannedByPath[$0] == nil }.sorted()
        return IndexDelta(toUpsert: toUpsert, toRemove: toRemove)
    }

    /// Infer a language tag from a file extension (for the index/UI).
    /// - Input: `ext` — String
    /// - Output: String
    /// - What: Infer a language tag from a file extension (for the index/UI).
    /// - Dependencies: нет
    package static func language(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "swift": return "swift"
        case "py": return "python"
        case "js", "mjs", "cjs": return "javascript"
        case "ts", "tsx": return "typescript"
        case "json": return "json"
        case "md", "markdown": return "markdown"
        case "yml", "yaml": return "yaml"
        case "sh", "bash": return "shell"
        case "c", "h": return "c"
        case "cpp", "cc", "hpp": return "cpp"
        case "rs": return "rust"
        case "go": return "go"
        case "java": return "java"
        case "rb": return "ruby"
        default: return ext.isEmpty ? "text" : ext.lowercased()
        }
    }
}

/// Human-readable indexing status for the UI (plan Блок 3 п.28).
package enum ProjectIndexStatus: Equatable {
    case idle
    case indexing(done: Int, total: Int)
    case upToDate(fileCount: Int)
    case error(String)

    package var label: String {
        switch self {
        case .idle: return "Idle"
        case .indexing(let done, let total): return "Indexing: \(done)/\(total) files"
        case .upToDate(let count): return "Up to date (\(count) files)"
        case .error(let msg): return "Error: \(msg)"
        }
    }
}
