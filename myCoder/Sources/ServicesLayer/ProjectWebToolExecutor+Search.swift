import Foundation

import MyCoderCore
import MyCoderStorage

extension ProjectWebToolExecutor {
    /// Grep a single file (path pointed at a file, not a directory).
    /// Same `path:line: text` hit format as the directory scan.
    /// - Input: `pattern` — String, `displayPath` — String, `fileURL` — URL
    /// - Output: String
    /// - What: Grep a single file (path pointed at a file, not a directory). Same `path:line: text` hit format as the directory scan.
    /// - Dependencies: `NSRegularExpression`, `Truncated`
    package func grepFile(pattern: String, displayPath: String, fileURL: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "error: bad regex" }
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return "error: cannot read \(displayPath)"
        }
        let hitLimit = 100
        var hits: [String] = []
        for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let s = String(line)
            if regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                if hits.count >= hitLimit {
                    hits.append("⚠️ Truncated: showing first \(hitLimit) matches")
                    break
                }
                hits.append("\(displayPath):\(i + 1): \(s.trimmingCharacters(in: .whitespaces))")
            }
        }
        return hits.isEmpty ? "(no matches)" : hits.joined(separator: "\n")
    }

    /// - Input: regex-паттерн и каталог.
    /// - Output: строки совпадений `path:line: text` или текст ошибки.
    /// - What: сканирует файлы с лимитами, помечая усечение.
    /// - Dependencies: `ProjectFileScanner`, `NSRegularExpression`.
    package func grep(pattern: String, in dir: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "error: bad regex" }
        var hits: [String] = []
        let scanned = ProjectFileScanner.scan(root: dir.path)
        let fileLimit = 500
        let hitLimit = 100
        var filesScanned = 0
        var truncatedFiles = false
        var truncatedHits = false

        scanLoop: for rec in scanned {
            if filesScanned >= fileLimit {
                truncatedFiles = true
                break
            }
            filesScanned += 1
            let fileURL = dir.appendingPathComponent(rec.path)
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let s = String(line)
                if regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                    // Round 29 R2: stop BEFORE exceeding the hit limit and warn,
                    // instead of silently returning a bare 100-line prefix.
                    if hits.count >= hitLimit {
                        truncatedHits = true
                        break scanLoop
                    }
                    hits.append("\(rec.path):\(i + 1): \(s.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        if hits.isEmpty {
            // Quality pass R29b: a bare "(no matches)" over a truncated scan
            // would hide the fact that files beyond the cap were never read.
            if truncatedFiles {
                return "(no matches)\n⚠️ Truncated: scanned \(fileLimit) of \(scanned.count) files"
            }
            return "(no matches)"
        }
        var result = hits.joined(separator: "\n")
        if truncatedFiles {
            result += "\n⚠️ Truncated: scanned \(fileLimit) of \(scanned.count) files"
        }
        if truncatedHits {
            result += "\n⚠️ Truncated: showing first \(hitLimit) matches"
        }
        return result
    }

    /// - Input: glob-паттерн и каталог.
    /// - Output: список путей или текст ошибки.
    /// - What: переводит glob в regex и обходит каталог.
    /// - Dependencies: `globToRegexPattern`, `fileManager`.
    package func glob(pattern: String, in dir: URL) -> String {
        guard let regexPattern = Self.globToRegexPattern(pattern),
              let regex = try? NSRegularExpression(pattern: regexPattern) else {
            return "error: invalid glob pattern"
        }
        // Standardize first: a scan root of "." produces a "/./"-suffixed
        // path, and on macOS the enumerator yields entries under the resolved
        // symlink target (/var → /private/var). Resolve BOTH sides so the
        // prefix comparison below cannot silently drop every entry.
        let stdDir = dir.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = stdDir.path
        let enumerator = fileManager.enumerator(at: stdDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var matches: [String] = []
        var truncated = false
        let matchLimit = 500
        while let fileURL = enumerator?.nextObject() as? URL {
            // Round 29 R3: patterns are matched against the path relative to the
            // scan root (glob semantics), so `src/*.swift` and `**/*.swift`
            // work; previously only lastPathComponent was tested and every
            // pattern containing "/" answered "(no matches)".
            let fullPath = fileURL.resolvingSymlinksInPath().path
            guard fullPath.hasPrefix(rootPath + "/") else { continue }
            let relPath = String(fullPath.dropFirst(rootPath.count + 1))
            let range = NSRange(relPath.startIndex..., in: relPath)
            if regex.firstMatch(in: relPath, range: range) != nil {
                if matches.count >= matchLimit {
                    truncated = true
                    break
                }
                matches.append(relPath)
            }
        }
        if matches.isEmpty { return "(no matches)" }
        var result = matches.sorted().joined(separator: "\n")
        if truncated {
            result += "\n⚠️ Truncated: showing first \(matchLimit) entries"
        }
        return result
    }

    /// Converts a glob pattern into an anchored regular expression string.
    /// `*` matches within one path segment (`[^/]*`), `**` spans segments
    /// (`.*/?`-style, consuming an adjacent `/`), `?` is `[^/]`, `[...]`
    /// classes pass through with glob's `!` negation translated to `^`, and
    /// everything else — including `/` and regex metacharacters — is escaped
    /// literally. Returns nil for invalid patterns (unterminated class).
    /// - Input: `pattern` — String
    /// - Output: String?
    /// - What: Converts a glob pattern into an anchored regular expression string. `*` matches within one path segment (`[^/]*`), `**` spans segments (`.*/?`-style, consuming an adjacent `/`), `?` is `[^/]`, `[...]` classes pass through with glob's `!` negation translated to `^`, and everything else — including `/` and regex metacharacters — is escaped literally. Returns nil for invalid patterns (unterminated class).
    /// - Dependencies: нет
    package static func globToRegexPattern(_ pattern: String) -> String? {
        guard !pattern.isEmpty else { return nil }
        var out = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "*":
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    out += ".*"
                    i += 2
                    if i < chars.count && chars[i] == "/" { i += 1 }
                } else {
                    out += "[^/]*"
                    i += 1
                }
            case "?":
                out += "[^/]"
                i += 1
            case "[":
                var j = i + 1
                if j < chars.count && chars[j] == "!" { j += 1 }
                if j < chars.count && chars[j] == "]" { j += 1 }
                while j < chars.count && chars[j] != "]" { j += 1 }
                guard j < chars.count else { return nil }
                var cls = String(chars[(i + 1)..<j])
                if cls.hasPrefix("!") { cls = "^" + cls.dropFirst() }
                out += "[" + cls + "]"
                i = j + 1
            case "]":
                return nil
            default:
                if ".()+^$|{}\\".contains(c) { out += "\\" }
                out.append(c)
                i += 1
            }
        }
        return out + "$"
    }
}
