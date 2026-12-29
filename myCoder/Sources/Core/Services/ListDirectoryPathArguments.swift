import Foundation

/// Byte-preserving local list_dir argument admission and canonical identity.
/// Values supplied as strings are never trimmed, unquoted or path-resolved.
package enum ListDirectoryPathArguments {
    package static let invalidMarker = "__mycoder_invalid_list_dir_path"
    package static let errorText = "error: invalid list_dir path: provide one nonempty string without NUL characters, or omit path for the current root. No directory was listed."

    private static let aliases: Set<String> = [
        "path", "file_path", "filepath", "file", "filename", "target_file",
        "target", "dir", "directory", "folder", "location",
    ]

    /// - Input: Optional model tool name.
    /// - Output: Whether its canonical name is list_dir.
    /// - What: Recognizes local listing aliases without granting execution.
    /// - Dependencies: WebToolProtocolEmulator.canonicalToolName, WebEmulatedTool.
    package static func isListDirectory(_ name: String?) -> Bool {
        guard let name else { return false }
        return WebToolProtocolEmulator.canonicalToolName(name) == WebEmulatedTool.listDir.rawValue
    }

    /// - Input: Original argument key.
    /// - Output: Whether the local directory path schema recognizes the key.
    /// - What: Normalizes key spelling only, never the path value.
    /// - Dependencies: aliases.
    package static func isPathAlias(_ key: String) -> Bool {
        aliases.contains(key.lowercased().replacingOccurrences(of: "-", with: "_"))
    }

    /// - Input: actual decoded string arguments, including a parser refusal marker.
    /// - Output: validation reason only when the request cannot name a single literal path.
    /// - What: omitted is valid; all explicitly supplied aliases must represent the same nonempty byte string.
    /// - Dependencies: Foundation Data.
    package static func violation(_ args: [String: String]) -> String? {
        guard args[invalidMarker] == nil else { return errorText }
        let supplied = args.filter { isPathAlias($0.key) }
        guard Set(supplied.keys.map { normalizedPathKey($0) }).count == supplied.count else { return errorText }
        let paths = supplied.map(\.value)
        guard paths.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else { return errorText }
        guard Set(paths.map { Data($0.utf8) }).count <= 1 else { return errorText }
        return nil
    }

    /// - Input: original typed JSON argument object.
    /// - Output: string projection or a safe refusal marker.
    /// - What: preserve presence and type before general stringification drops null.
    /// - Dependencies: JSONValue.
    package static func project(_ object: [String: JSONValue]) -> [String: String] {
        guard object.allSatisfy({ key, value in
            guard isPathAlias(key) else { return true }
            if case .string = value { return true }
            return false
        }) else { return [invalidMarker: "1"] }
        let args = object.compactMapValues(\.argumentText)
        return violation(args) == nil ? args : [invalidMarker: "1"]
    }

    /// - Input: valid, noncanonical request argument names.
    /// - Output: one canonical path key and all unrelated values, or untouched invalid arguments.
    /// - What: duplicate aliases with byte-equivalent values are harmless; omission means the existing root default.
    /// - Dependencies: violation.
    package static func normalized(_ args: [String: String]) -> [String: String] {
        guard violation(args) == nil else { return args }
        var result = args.filter { !isPathAlias($0.key) }
        result["path"] = args.first(where: { isPathAlias($0.key) })?.value ?? "."
        return result
    }

    /// - Input: JSON source text.
    /// - Output: JSON syntax spacing repaired without changing quoted string scalars.
    /// - What: convert NBSP outside strings only, retaining the original data bytes inside quotes.
    /// - Dependencies: Foundation Unicode.
    package static func normalizeJSONSpacing(_ input: String) -> String {
        var scalars = String.UnicodeScalarView()
        var inString = false
        var escaped = false
        for scalar in input.unicodeScalars {
            if inString {
                scalars.append(scalar)
                if escaped { escaped = false }
                else if scalar == "\\" { escaped = true }
                else if scalar == "\"" { inString = false }
            } else {
                if scalar == "\"" { inString = true }
                scalars.append(scalar == "\u{00a0}" ? " " : scalar)
            }
        }
        return String(scalars)
    }

    /// - Input: One path argument key.
    /// - Output: Lowercase key with dash spelling normalized.
    /// - What: Provides exact duplicate-key identity before path value projection.
    /// - Dependencies: String.
    private static func normalizedPathKey(_ key: String) -> String {
        key.lowercased().replacingOccurrences(of: "-", with: "_")
    }

    /// Keep a refusal marker before a dictionary can overwrite a repeated path
    /// occurrence. Distinct aliases may still agree byte-for-byte.
    /// - Input: One occurrence, original key, destination arguments and strict-listing flag.
    /// - Output: Destination dictionary updated in place, or refusal marker.
    /// - What: Detects repeated normalized path keys before an overwrite; leaves other dialect behavior intact.
    /// - Dependencies: isPathAlias, normalizedPathKey.
    package static func record(_ value: String, for key: String, in args: inout [String: String],
                               strictPath: Bool) {
        if strictPath, isPathAlias(key),
           args.keys.contains(where: { normalizedPathKey($0) == normalizedPathKey(key) }) {
            args[invalidMarker] = "1"
            return
        }
        args[key] = value
    }

    /// Strict key/value dialect only for list_dir. A quote must terminate, and
    /// unparsed material cannot silently turn an explicit path into omission.
    /// - Input: Literal key/value text with optional informal quoted syntax.
    /// - Output: Parsed argument strings or explicit refusal marker.
    /// - What: Requires complete pairs and closing quote delimiters, preserving path bytes.
    /// - Dependencies: String indices, record.
    package static func strictPairs(_ text: String, allowInformalQuotes: Bool = false) -> [String: String] {
        var args: [String: String] = [:]
        var cursor = text.startIndex
        /// - Input: Captured source text and cursor.
        /// - Output: Cursor advanced over whitespace.
        /// - What: Consumes syntax spacing between pairs only.
        /// - Dependencies: String.Index, Character.isWhitespace.
        func skipWhitespace() {
            while cursor < text.endIndex, text[cursor].isWhitespace { cursor = text.index(after: cursor) }
        }
        /// - Input: A candidate argument-key character.
        /// - Output: Whether it belongs to the accepted ASCII key grammar.
        /// - What: Restricts pair scanning to existing key-name syntax.
        /// - Dependencies: Character.
        func keyCharacter(_ char: Character) -> Bool {
            char.isASCII && (char.isLetter || char.isNumber || char == "_" || char == "." || char == "-")
        }
        while true {
            skipWhitespace()
            guard cursor < text.endIndex else { return args }
            let start = cursor
            guard text[cursor].isASCII, text[cursor].isLetter || text[cursor] == "_" else {
                return [invalidMarker: "1"]
            }
            while cursor < text.endIndex, keyCharacter(text[cursor]) { cursor = text.index(after: cursor) }
            let key = String(text[start..<cursor])
            let afterKey = cursor
            skipWhitespace()
            var separatedValue = false
            if cursor < text.endIndex, text[cursor] == "=" {
                cursor = text.index(after: cursor)
                let afterEquals = cursor
                skipWhitespace()
                separatedValue = afterEquals != cursor
            } else {
                guard allowInformalQuotes, afterKey != cursor, cursor < text.endIndex,
                      text[cursor] == "\"" || text[cursor] == "'" else { return [invalidMarker: "1"] }
            }
            guard cursor < text.endIndex else { return [invalidMarker: "1"] }
            let value: String
            if text[cursor] == "\"" || text[cursor] == "'" {
                let quote = text[cursor]
                cursor = text.index(after: cursor)
                let valueStart = cursor
                guard let end = text[cursor...].firstIndex(of: quote) else { return [invalidMarker: "1"] }
                value = String(text[valueStart..<end])
                cursor = text.index(after: end)
                guard cursor == text.endIndex || text[cursor].isWhitespace else { return [invalidMarker: "1"] }
            } else {
                let valueStart = cursor
                while cursor < text.endIndex, !text[cursor].isWhitespace { cursor = text.index(after: cursor) }
                value = String(text[valueStart..<cursor])
                // "path= limit=..." is an omitted value, not a new literal path.
                // A contiguous bare or explicitly quoted "=" remains literal data.
                if separatedValue, let eq = value.firstIndex(of: "="),
                   let first = value[..<eq].first, first.isASCII,
                   first.isLetter || first == "_", value[..<eq].allSatisfy(keyCharacter) {
                    return [invalidMarker: "1"]
                }
            }
            record(value, for: key, in: &args, strictPath: true)
        }
    }

    /// Detect normalized same-key occurrences in a raw JSON object *before*
    /// JSONDecoder's dictionary contract loses them. Escaped key spelling is
    /// decoded, string values and separate object scopes are not treated as keys.
    /// - Input: Raw JSON source and optional enclosing argument-envelope check.
    /// - Output: True for repeated normalized path keys or competing enabled envelopes.
    /// - What: Scans decoded key names inside their own object before dictionary projection.
    /// - Dependencies: UTF-8 byte scan, JSONDecoder, normalizedPathKey.
    package static func hasRepeatedPathKey(inJSON source: String,
                                           includingArgumentEnvelope: Bool = false) -> Bool {
        let bytes = Array(source.utf8)
        var frames: [(isObject: Bool, pathKeys: Set<String>)] = []
        var i = 0
        while i < bytes.count {
            switch bytes[i] {
            case 123:
                frames.append((true, []))
                i += 1
            case 91:
                frames.append((false, []))
                i += 1
            case 125, 93:
                if !frames.isEmpty { frames.removeLast() }
                i += 1
            case 34:
                let start = i
                i += 1
                while i < bytes.count {
                    if bytes[i] == 92 { i += 2 }
                    else if bytes[i] == 34 {
                        i += 1
                        break
                    }
                    else { i += 1 }
                }
                guard i <= bytes.count, i > start, bytes[i - 1] == 34 else { return false }
                var lookahead = i
                while lookahead < bytes.count, [9, 10, 13, 32].contains(bytes[lookahead]) { lookahead += 1 }
                guard lookahead < bytes.count, bytes[lookahead] == 58,
                      let frame = frames.indices.last, frames[frame].isObject,
                      let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) else { continue }
                let identity: String
                if isPathAlias(key) {
                    identity = normalizedPathKey(key)
                } else if includingArgumentEnvelope, ["args", "arguments", "parameters"].contains(key) {
                    // Existing decoders choose one envelope. Multiple spellings
                    // or duplicate keys could otherwise hide an explicit invalid path.
                    identity = "__argument_envelope"
                } else { continue }
                if !frames[frame].pathKeys.insert(identity).inserted { return true }
            default: i += 1
            }
        }
        return false
    }

    /// A verified decoded JSON batch also needs per-element original spelling:
    /// return exactly one raw source value per top-level array element.
    /// - Input: Raw decoded JSON batch source.
    /// - Output: Original source spelling per top-level element, or nil.
    /// - What: Tracks depth and quoted strings to keep duplicate checking scoped to each call.
    /// - Dependencies: UTF-8 byte scan.
    package static func rawBatchElements(_ source: String) -> [String]? {
        let bytes = Array(source.utf8)
        let whitespace: Set<UInt8> = [9, 10, 13, 32]
        guard let first = bytes.firstIndex(where: { !whitespace.contains($0) }) else { return nil }
        if bytes[first] != 91 { return [source] }
        var elements: [String] = []
        var start = first + 1
        var i = start
        var depth = 0
        var inString = false
        while i < bytes.count {
            let b = bytes[i]
            if inString {
                if b == 92 {
                    i += 2
                    continue
                }
                if b == 34 { inString = false }
            } else if b == 34 { inString = true }
            else if b == 123 || b == 91 { depth += 1 }
            else if b == 125 || (b == 93 && depth > 0) { depth -= 1 }
            else if depth == 0, b == 44 || b == 93 {
                let element = bytes[start..<i]
                if element.contains(where: { !whitespace.contains($0) }) {
                    elements.append(String(decoding: element, as: UTF8.self))
                }
                if b == 93 { return elements }
                start = i + 1
            }
            i += 1
        }
        return nil
    }

    /// - Input: Original optional JSON call source and tool name.
    /// - Output: Whether the local list_dir call must be refused.
    /// - What: Rejects missing original source or repeated path/envelope keys only for local listings.
    /// - Dependencies: isListDirectory, normalizeJSONSpacing, hasRepeatedPathKey.
    package static func refusesRawJSON(_ source: String?, toolName: String?) -> Bool {
        guard isListDirectory(toolName) else { return false }
        guard let source else { return true }
        return hasRepeatedPathKey(inJSON: normalizeJSONSpacing(source), includingArgumentEnvelope: true)
    }
}
