import Foundation

import MyCoderCore
import MyCoderStorage
// MARK: - Wire types

/// One zero-based LSP position (line + UTF-16 character offset).
package struct LSPPosition: Codable, Equatable, Sendable {
    package var line: Int
    package var character: Int

    package init(line: Int, character: Int) {
        self.line = line
        self.character = character
    }

}

package struct LSPRange: Codable, Equatable, Sendable {
    package var start: LSPPosition
    package var end: LSPPosition

    package init(start: LSPPosition, end: LSPPosition) {
        self.start = start
        self.end = end
    }

}

package struct LSPLocation: Codable, Equatable, Sendable {
    package var uri: String
    package var range: LSPRange

    package init(uri: String, range: LSPRange) {
        self.uri = uri
        self.range = range
    }

}

/// The subset of `textDocument/publishDiagnostics` the agent needs.
package struct LSPDiagnostic: Codable, Equatable, Sendable {
    package var range: LSPRange
    package var severity: Int?
    package var message: String
    package var source: String?

    package init(range: LSPRange, severity: Int? = nil, message: String, source: String? = nil) {
        self.range = range
        self.severity = severity
        self.message = message
        self.source = source
    }

}

// MARK: - JSON-RPC framing

/// Encodes and decodes the LSP base protocol: `Content-Length: N\r\n\r\n`.
/// Pure functions only, so framing bugs are testable without a server.
package enum LSPMessageCodec {
    package struct Decoded: Equatable {
        package var messages: [Data]
        package var remaining: Data

        package init(messages: [Data], remaining: Data) {
            self.messages = messages
            self.remaining = remaining
        }

    }

    /// Wraps one JSON payload into an LSP frame.
    /// Input: JSON bytes. Output: header + body. No dependencies.
    /// - Input: `json` — Data
    /// - Output: Data
    /// - What: Wraps one JSON payload into an LSP frame.
    /// - Dependencies: `Content`, `Length`
    package static func frame(json: Data) -> Data {
        var data = Data("Content-Length: \(json.count)\r\n\r\n".utf8)
        data.append(json)
        return data
    }

    /// Extracts every complete frame from a stream buffer and returns the
    /// unfinished tail. Input: accumulated bytes. Output: messages + remainder.
    /// Dependencies: Foundation only.
    /// - Input: `buffer` — Data
    /// - Output: Decoded
    /// - What: Extracts every complete frame from a stream buffer and returns the unfinished tail. Input: accumulated bytes. Output: messages + remainder.
    /// - Dependencies: `Decoded`
    package static func decode(buffer: Data) -> Decoded {
        // Rebase once so every offset below is a plain distance from byte 0.
        // `Data` slices keep the PARENT's indices (and `removeFirst` leaves
        // `startIndex` advanced), so mixing `range(of:)` results with `prefix`
        // read the second header from the wrong base — the original bug where
        // only the first frame of a two-frame buffer was decoded.
        let input = Data(buffer)
        var messages: [Data] = []
        var cursor = 0
        while cursor < input.count {
            guard let headerEnd = headerTerminator(in: input, from: cursor) else { break }
            let headerData = input.subdata(in: cursor..<headerEnd.offset)
            guard let length = contentLength(in: headerData), length >= 0 else {
                // A malformed header can never become a frame: skip it so the
                // stream cannot spin forever on the same bytes.
                cursor = headerEnd.endOffset
                continue
            }
            guard input.count >= headerEnd.endOffset + length else { break }
            messages.append(input.subdata(in: headerEnd.endOffset..<(headerEnd.endOffset + length)))
            cursor = headerEnd.endOffset + length
        }
        let remaining = cursor < input.count
            ? input.subdata(in: cursor..<input.count)
            : Data()
        return Decoded(messages: messages, remaining: remaining)
    }

    private struct HeaderEnd {
        package let offset: Int
        package let endOffset: Int
    }

    /// - Input: данные и смещение.
    /// - Output: границы заголовка или nil.
    /// - What: ищет `\r\n\r\n`, затем `\n\n`.
    /// - Dependencies: `HeaderEnd`.
    private static func headerTerminator(in data: Data, from offset: Int) -> HeaderEnd? {
        let searchRange = offset..<data.count
        if let range = data.range(of: Data("\r\n\r\n".utf8), in: searchRange) {
            return HeaderEnd(offset: range.lowerBound, endOffset: range.upperBound)
        }
        if let range = data.range(of: Data("\n\n".utf8), in: searchRange) {
            return HeaderEnd(offset: range.lowerBound, endOffset: range.upperBound)
        }
        return nil
    }

    /// - Input: заголовок.
    /// - Output: Content-Length или nil.
    /// - What: ищет строку `Content-Length:` без учёта регистра.
    /// - Dependencies: Foundation.
    private static func contentLength(in header: Data) -> Int? {
        guard let text = String(data: header, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 2, parts[0].lowercased() == "content-length" else { continue }
            return Int(parts[1])
        }
        return nil
    }
}

// MARK: - Language mapping

package struct LSPLanguage: Equatable, Sendable {
    package let id: String
    package let displayName: String

    package init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }

}

/// Maps a file extension to the LSP language id and to the display name used
/// in `~/.mycoder/lsp.json` (`languages: ["Swift", ...]`).
package enum LSPLanguageMap {
    private static let byExtension: [String: LSPLanguage] = [
        "swift": LSPLanguage(id: "swift", displayName: "Swift"),
        "ts": LSPLanguage(id: "typescript", displayName: "TypeScript"),
        "tsx": LSPLanguage(id: "typescriptreact", displayName: "TypeScript"),
        "mts": LSPLanguage(id: "typescript", displayName: "TypeScript"),
        "cts": LSPLanguage(id: "typescript", displayName: "TypeScript"),
        "js": LSPLanguage(id: "javascript", displayName: "JavaScript"),
        "jsx": LSPLanguage(id: "javascriptreact", displayName: "JavaScript"),
        "mjs": LSPLanguage(id: "javascript", displayName: "JavaScript"),
        "cjs": LSPLanguage(id: "javascript", displayName: "JavaScript"),
        "py": LSPLanguage(id: "python", displayName: "Python"),
        "pyi": LSPLanguage(id: "python", displayName: "Python"),
        "rs": LSPLanguage(id: "rust", displayName: "Rust"),
        "go": LSPLanguage(id: "go", displayName: "Go"),
        "c": LSPLanguage(id: "c", displayName: "C"),
        "h": LSPLanguage(id: "c", displayName: "C"),
        "cc": LSPLanguage(id: "cpp", displayName: "C++"),
        "cpp": LSPLanguage(id: "cpp", displayName: "C++"),
        "cxx": LSPLanguage(id: "cpp", displayName: "C++"),
        "hpp": LSPLanguage(id: "cpp", displayName: "C++"),
        "hh": LSPLanguage(id: "cpp", displayName: "C++"),
        "hxx": LSPLanguage(id: "cpp", displayName: "C++"),
        "m": LSPLanguage(id: "objective-c", displayName: "Objective-C"),
        "mm": LSPLanguage(id: "objective-cpp", displayName: "Objective-C"),
        "java": LSPLanguage(id: "java", displayName: "Java"),
        "html": LSPLanguage(id: "html", displayName: "HTML"),
        "htm": LSPLanguage(id: "html", displayName: "HTML"),
        "css": LSPLanguage(id: "css", displayName: "CSS"),
        "scss": LSPLanguage(id: "scss", displayName: "SCSS"),
        "less": LSPLanguage(id: "less", displayName: "Less"),
        "json": LSPLanguage(id: "json", displayName: "JSON"),
        "jsonc": LSPLanguage(id: "jsonc", displayName: "JSON"),
        "zig": LSPLanguage(id: "zig", displayName: "Zig")
    ]

    /// Input: a file path. Output: its language, or nil when LSP cannot help.
    /// - What: определяет язык по расширению через `byExtension`.
    /// - Dependencies: `byExtension`.
    package static func language(forPath path: String) -> LSPLanguage? {
        let ext = (path as NSString).pathExtension.lowercased()
        return byExtension[ext]
    }

    /// Whether a configured server's `languages` list covers this language.
    /// Comparison is case-insensitive because configs are user-editable.
    /// - Input: `languages` — [String], `language` — LSPLanguage
    /// - Output: Bool
    /// - What: Whether a configured server's `languages` list covers this language. Comparison is case-insensitive because configs are user-editable.
    /// - Dependencies: `LSPLanguage`
    package static func serverSupports(languages: [String], language: LSPLanguage) -> Bool {
        languages.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(language.displayName) == .orderedSame
        }
    }
}

// MARK: - Positions and URIs

package enum LSPPositionLogic {
    /// Converts a 1-based user line/column to the zero-based UTF-16 position
    /// LSP expects. Input: line, column, full text. Output: clamped position.
    /// Dependencies: Foundation string indexing.
    /// - Input: `line` — Int, `column` — Int, `text` — String
    /// - Output: LSPPosition
    /// - What: Converts a 1-based user line/column to the zero-based UTF-16 position LSP expects. Input: line, column, full text. Output: clamped position.
    /// - Dependencies: `LSPPosition`
    package static func position(line: Int, column: Int, in text: String) -> LSPPosition {
        let lines = text.components(separatedBy: "\n")
        let lineIndex = max(0, min(line - 1, max(0, lines.count - 1)))
        let lineText = lines.isEmpty ? "" : lines[lineIndex]
        let columnIndex = max(0, column - 1)
        let prefix = lineText.prefix(min(columnIndex, lineText.count))
        return LSPPosition(line: lineIndex, character: prefix.utf16.count)
    }

    /// Converts a zero-based LSP position back to the 1-based line/column the
    /// agent sees. Input: position + text. Output: line, column.
    /// - Input: `position` — LSPPosition, `text` — String
    /// - Output: (line: Int, column: Int)
    /// - What: Converts a zero-based LSP position back to the 1-based line/column the agent sees. Input: position + text. Output: line, column.
    /// - Dependencies: `LSPPosition`, `UTF16.self`
    package static func userPosition(_ position: LSPPosition, in text: String) -> (line: Int, column: Int) {
        let lines = text.components(separatedBy: "\n")
        let lineIndex = max(0, min(position.line, max(0, lines.count - 1)))
        let lineText = lines.isEmpty ? "" : lines[lineIndex]
        let clamped = max(0, min(position.character, lineText.utf16.count))
        let prefix = String(decoding: lineText.utf16.prefix(clamped), as: UTF16.self)
        return (lineIndex + 1, prefix.count + 1)
    }
}

package enum LSPDocumentURI {
    /// Input: filesystem path. Output: percent-encoded `file://` URI.
    /// - What: превращает путь в `file://` URI с экранированием.
    /// - Dependencies: `URL.absoluteString`.
    package static func make(path: String) -> String {
        URL(fileURLWithPath: path).absoluteString
    }

    /// Input: `file://` URI. Output: filesystem path (percent-decoded).
    /// - What: декодирует `file://` URI в файловый путь.
    /// - Dependencies: `URL.path`.
    package static func path(fromURI uri: String) -> String {
        URL(string: uri)?.path ?? uri
    }
}

// MARK: - Diagnostics report

package enum LSPDiagnosticsFormatter {
    /// Formats diagnostics as a compact, model-readable report.
    /// Input: display path, diagnostics, cap. Output: text with counts and
    /// one-based positions. Dependencies: none.
    /// - Input: `path` — String, `diagnostics` — [LSPDiagnostic], `maxItems` — Int
    /// - Output: String
    /// - What: Formats diagnostics as a compact, model-readable report. one-based positions. Dependencies: none.
    /// - Dependencies: `LSPDiagnostic`, `LSP`
    package static func summary(path: String,
                        diagnostics: [LSPDiagnostic],
                        maxItems: Int = 20) -> String {
        guard !diagnostics.isEmpty else {
            return "LSP diagnostics for \(path): no errors or warnings."
        }
        let errors = diagnostics.filter { $0.severity == 1 }.count
        let warnings = diagnostics.filter { $0.severity == 2 }.count
        let counts = [errors > 0 ? "\(errors) error\(errors == 1 ? "" : "s")" : nil,
                      warnings > 0 ? "\(warnings) warning\(warnings == 1 ? "" : "s")" : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
        var lines = ["LSP diagnostics for \(path): \(counts.isEmpty ? "\(diagnostics.count) issue(s)" : counts)"]
        for diagnostic in diagnostics.prefix(max(0, maxItems)) {
            let line = diagnostic.range.start.line + 1
            let column = diagnostic.range.start.character + 1
            let severity = label(for: diagnostic.severity)
            let source = diagnostic.source.map { " [\($0)]" } ?? ""
            lines.append("- \(severity) \(line):\(column): \(diagnostic.message)\(source)")
        }
        if diagnostics.count > maxItems {
            lines.append("- and \(diagnostics.count - maxItems) more")
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: severity LSP.
    /// - Output: `error`/`warning`/`info`/…
    /// - What: маппит числовой код на строку.
    /// - Dependencies: нет.
    private static func label(for severity: Int?) -> String {
        switch severity {
        case 1: return "error"
        case 2: return "warning"
        case 3: return "info"
        case 4: return "hint"
        default: return "issue"
        }
    }
}
