import Foundation

import MyCoderCore
import MyCoderStorage
/// Read-side helpers for the emulated file tools, split out of
/// `ProjectWebToolExecutor.swift` to keep that module inside the 600-line
/// budget. They are pure formatting/parsing functions with no executor state.
extension ProjectWebToolExecutor {

    /// MIME type for an image file extension (used by the ATTACHED_IMAGE
    /// protocol between readFile and the web driver).
    /// Input: file extension. Output: MIME string. What: maps an image extension to its MIME type. Dependencies: none.
    package static func imageMIME(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "tiff", "tif": return "image/tiff"
        default: return "image/png"
        }
    }

    /// Parse an ATTACHED_IMAGE result produced by `readFile` on an image.
    /// Input: tool result string. Output: (mime, raw bytes) for a well-formed
    /// marker, nil otherwise. What: decodes the ATTACHED_IMAGE marker back into bytes. Dependencies: none.
    package static func parseAttachedImage(from result: String) -> (mime: String, data: Data)? {
        guard result.hasPrefix("ATTACHED_IMAGE:") else { return nil }
        let remainder = String(result.dropFirst("ATTACHED_IMAGE:".count))
        let parts = remainder.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              let data = Data(base64Encoded: String(parts[1])) else { return nil }
        return (String(parts[0]), data)
    }

    /// Line-windowed read (Claude Code Read parity): return lines
    /// [offset, offset+limit) 1-based with an explicit range header so the
    /// model knows exactly which window it got and can page further. The
    /// 8000-char web bound still applies inside the window.
    /// Input: full text, display path, 1-based offset, optional line limit.
    /// Output: header + window (bounded). What: returns the requested 1-based line window under the web char bound. Dependencies: none.
    package static func windowedRead(_ content: String, path: String, offset: Int, limit: Int?) -> String {
        windowedReadOutcome(content, path: path, offset: offset, limit: limit).text
    }

    /// A host read can obtain the file bytes yet fail the requested line window.
    /// Keep that distinction at the typed formatting boundary, not in result prose.
    enum TextReadOutcome {
        case success(String)
        case offsetBeyondEnd(String, offset: Int, actualLineCount: Int)

        var text: String {
            switch self {
            case .success(let result), .offsetBeyondEnd(let result, _, _): return result
            }
        }
    }

    /// - Input: Full file text and the existing effective line-window arguments.
    /// - Output: Exact unchanged window text and typed success or invalid offset.
    /// - What: Distinguish actual requested-window success from an out-of-range
    ///   tool result, without interpreting literal file content as failure text.
    /// - Dependencies: String line components; windowedRead.
    static func windowedReadOutcome(_ content: String, path: String, offset: Int, limit: Int?) -> TextReadOutcome {
        let lines = content.components(separatedBy: "\n")
        let total = lines.count
        let start = max(1, offset)
        guard start <= total else {
            return .offsetBeyondEnd("error: offset \(start) is beyond the end of \(path) (\(total) lines)",
                                    offset: start, actualLineCount: total)
        }
        let end: Int
        if let limit = limit, limit > 0 {
            // Clamp the count before addition: Int.max is a valid positive
            // limit, and the resulting line index cannot exceed total.
            end = start + min(limit - 1, total - start)
        } else {
            end = total
        }
        let slice = lines[(start - 1)..<end].joined(separator: "\n")
        let header = "[\(path): lines \(start)–\(end) of \(total)]"
        let charCap = 8000
        guard slice.count > charCap else { return .success("\(header)\n\(slice)") }
        let head = String(slice.prefix(charCap))
        return .success("\(header)\n\(head)\n\n[truncated within window: showing first \(charCap) chars of lines \(start)–\(end). Narrow the window with limit/offset to read more.]")
    }

    /// Web-chat-friendly bounded read: vendor chats split large pastes into
    /// parts and free models answer EACH part instead of honoring the
    /// continuation header (audit: Kimi answered mid-split, killing the turn).
    /// 8000 chars keeps a tool_result within ~2 chunks; the range header
    /// tells the model exactly what it got so it can request the next window.
    /// Input: full text + display path. Output: text capped at 8000 chars with
    /// a truncation hint. Dependencies: none.
    package static func webBoundedRead(_ content: String, path: String) -> String {
        let limit = 8000
        guard content.count > limit else { return content }
        let head = content.prefix(limit)
        let lineHint = content.count > limit
            ? "\n\n[truncated: lines 1–\(head.filter { $0 == "\n" }.count + 1) of \(content.filter { $0 == "\n" }.count + 1); file has \(content.count) chars total. Ask to read more with a wider range if needed.]"
            : ""
        return head + lineHint
    }

    // MARK: - Path resolution & shell-safe file operations (moved from the main executor file for the 600-line budget)

    /// Resolve a tool path against the project root.
    ///
    /// An absolute path is used as it is: `appendingPathComponent` would glue
    /// it onto the root and produce a path that does not exist, so every
    /// absolute path outside the project resolved to a missing file.
    /// - Input: `path` — String
    /// - Output: URL
    /// - What: Resolve a tool path against the project root.
    /// - Dependencies: нет
    package func url(for path: String) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: projectRoot).appendingPathComponent(path)
    }

    /// Wraps a value in single quotes so `$()`, backticks, `&&`, `;`, `|`,
    /// `>`, globs and whitespace lose their shell meaning. A literal `'`
    /// becomes the standard `'\''` escape sequence.
    /// - Input: `value` — String
    /// - Output: String
    /// - What: Wraps a value in single quotes so `$()`, backticks, `&&`, `;`, `|`, `>`, globs and whitespace lose their shell meaning. A literal `'` becomes the standard `'\''` escape sequence.
    /// - Dependencies: нет
    package static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs a file-modifying tool under the project's undo manager when one is
    /// configured: snapshot the pre-change state, execute, record the undo
    /// entry and a `request_history` row. Without an undo manager (tests / no
    /// open project) the plain write runs unchanged.
    /// - Input: approved operation, file URL and exact UTF-8 text.
    /// - Output: нет
    /// - What: Runs a file-modifying tool under the project's undo manager when one is configured: snapshot the pre-change state, execute, record the undo entry and a `request_history` row. Without an undo manager (tests / no open project) the plain write runs unchanged.
    /// - Dependencies: нет
    package func performFileOperation(operation: String, fileURL: URL, writtenUTF8: String) throws {
        if creatingFirstProjectFile {
            try Task.checkCancellation()
            try Data(writtenUTF8.utf8).write(to: fileURL, options: .withoutOverwriting)
            return
        }
        guard let undoManager, let sessionId else {
            try writtenUTF8.write(to: fileURL, atomically: true, encoding: .utf8)
            return
        }
        try undoManager.writeUTF8WithUndo(writtenUTF8, operation: operation, fileURL: fileURL,
                                         sessionId: sessionId, messageId: messageId)
        try undoManager.db.recordRequestHistory(
            sessionId: sessionId,
            type: "file_edit",
            payload: "{\"path\":\"\(fileURL.path)\",\"operation\":\"\(operation)\"}"
        )
    }
}
