import Foundation
import MyCoderCore

/// Redaction for display only. Keep JSON string contents structured even when
/// an upstream stream embeds another JSON document in a string field.
package enum RawDiagnosticRedaction {
    private static let maximumJSONDepth = 8
    private static let maximumJSONBytes = 512 * 1024
    private static let hiddenJSON = #""…[masked]""#

    /// - Input: one raw JSON/SSE event or diagnostic text.
    /// - Output: masked event, keeping its SSE prefix and ordinary content.
    /// - What: redacts decoded JSON string values before they can reach either view.
    /// - Dependencies: SecretRedactor, JSONSerialization.
    package static func redact(_ event: String) -> String {
        var budget = maximumJSONBytes
        let trimmed = event.drop(while: \.isWhitespace)
        guard trimmed.hasPrefix("data:") else {
            return redactPayload(event, depth: 0, budget: &budget)
        }
        let colonEnd = trimmed.index(trimmed.startIndex, offsetBy: "data:".count)
        let start = trimmed[colonEnd...].drop(while: \.isWhitespace).startIndex
        return String(event[..<start])
            + redactPayload(String(event[start...]), depth: 0, budget: &budget)
    }

    /// - Input: JSON candidate or plain text and remaining parse budget.
    /// - Output: ordinary masked text or syntactically valid, masked JSON.
    /// - What: bounds decoded JSON work and fails closed on too large/deep payloads.
    /// - Dependencies: SecretRedactor, JSONSerialization.
    private static func redactPayload(_ payload: String, depth: Int, budget: inout Int) -> String {
        guard let first = payload.first(where: { !$0.isWhitespace }),
              first == "{" || first == "[" || first == "\"" else {
            return SecretRedactor.redact(payload)
        }
        let byteCount = payload.utf8.count
        guard depth < maximumJSONDepth, byteCount <= budget else { return hiddenJSON }
        budget -= byteCount

        let bytes = Array(payload.utf8)
        guard isJSON(Data(bytes)) else { return SecretRedactor.redact(payload) }
        let structured = redactStringTokens(bytes, depth: depth, budget: &budget)
        // Retain field-name / Bearer heuristics across JSON syntax, in addition
        // to what was masked in decoded values.
        let masked = SecretRedactor.redact(structured)
        return masked == structured || isJSON(Data(masked.utf8)) ? masked : hiddenJSON
    }

    /// - Input: bytes of validated JSON.
    /// - Output: JSON with sensitive field values and decoded secrets masked.
    /// - What: preserves the exact formatting of unrelated keys and values.
    /// - Dependencies: JSONSerialization.
    private static func redactStringTokens(_ bytes: [UInt8], depth: Int, budget: inout Int) -> String {
        var index = 0
        var copied = 0
        var output: [UInt8] = []
        while let range = nextStringToInspect(in: bytes, index: &index) {
            guard let original = try? JSONSerialization.jsonObject(
                with: Data(bytes[range]), options: [.fragmentsAllowed]
            ) as? String else { return hiddenJSON }
            let next = skipWhitespace(bytes, from: index)
            if next < bytes.count, bytes[next] == 0x3A {
                let key = original.lowercased().filter { $0 != "_" && $0 != "-" }
                if ["apikey", "token", "secret", "password"].contains(where: { key.hasSuffix($0) }) {
                    let start = skipWhitespace(bytes, from: next + 1)
                    guard let end = valueEnd(in: bytes, from: start) else { return hiddenJSON }
                    output.append(contentsOf: bytes[copied..<start])
                    output.append(contentsOf: hiddenJSON.utf8)
                    copied = end
                    index = end
                    continue
                }
            }
            let masked = redactPayload(original, depth: depth + 1, budget: &budget)
            guard masked != original else { continue }
            guard let encoded = try? JSONSerialization.data(
                withJSONObject: masked, options: [.fragmentsAllowed, .withoutEscapingSlashes]
            ) else { return hiddenJSON }
            output.append(contentsOf: bytes[copied..<range.lowerBound])
            output.append(contentsOf: encoded)
            copied = range.upperBound
        }
        output.append(contentsOf: bytes[copied...])
        return String(decoding: output, as: UTF8.self)
    }

    /// - Input: validated UTF-8 JSON and the position after a key or colon.
    /// - Output: next non-whitespace byte index, or the end.
    /// - What: skips only the four whitespace characters permitted in JSON.
    /// - Dependencies: none.
    private static func skipWhitespace(_ bytes: [UInt8], from start: Int) -> Int {
        var cursor = start
        while cursor < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[cursor]) { cursor += 1 }
        return cursor
    }

    /// - Input: validated JSON and the start of a sensitive field's value.
    /// - Output: exclusive end of the complete value, or nil on unexpected input.
    /// - What: skips a scalar or nested container in one pass. Delimiters
    ///   inside strings are data, including after an escaped quote.
    /// - Dependencies: none.
    private static func valueEnd(in bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        var nesting = 0
        var quoted = false
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                if byte == 0x5C { index += 1 }
                else if byte == 0x22 { quoted = false }
            } else {
                switch byte {
                case 0x22: quoted = true
                case 0x5B, 0x7B: nesting += 1
                case 0x5D, 0x7D:
                    if nesting == 0 { return index > start ? index : nil }
                    nesting -= 1
                case 0x2C, 0x20, 0x09, 0x0A, 0x0D:
                    if nesting == 0 { return index > start ? index : nil }
                default: break
                }
            }
            index += 1
        }
        // A field value must be followed by another field or a closing brace.
        return nil
    }

    /// - Input: validated JSON and byte cursor.
    /// - Output: next escaped or potentially nested JSON string token, if any.
    /// - What: skips escaped delimiters and leaves ordinary tokens untouched.
    /// - Dependencies: none.
    private static func nextStringToInspect(in bytes: [UInt8], index: inout Int) -> Range<Int>? {
        while index < bytes.count {
            let start = index
            index += 1
            guard bytes[start] == 0x22 else { continue }
            var hasEscape = false
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                if byte == 0x5C {
                    hasEscape = true
                    index += 1 // A valid JSON escape always has a following byte.
                } else if byte == 0x22 {
                    let first = bytes[(start + 1)..<(index - 1)].first {
                        $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D
                    }
                    let next = skipWhitespace(bytes, from: index)
                    if hasEscape || first == 0x7B || first == 0x5B
                        || (next < bytes.count && bytes[next] == 0x3A) { return start..<index }
                    break
                }
            }
        }
        return nil
    }

    /// - Input: bytes to validate; JSON fragments are permitted by the provider.
    /// - Output: whether Foundation can decode the complete payload.
    /// - What: prevents string masking from producing syntactically broken JSON.
    /// - Dependencies: JSONSerialization.
    private static func isJSON(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil
    }
}
