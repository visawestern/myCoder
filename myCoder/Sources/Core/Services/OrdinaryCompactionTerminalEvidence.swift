import Foundation

/// Raw response evidence, independent of presentation visibility and provider
/// token-fit estimates. Only the exact transport parser may attach it to
/// an already claimed body; loading a journal never recreates this witness.
package struct OrdinaryCompactionVerifiedTerminal: Equatable, Sendable {
    package enum Kind: String, Equatable, Sendable { case textStop, nativeTools, outputLimit }
    package enum Framing: String, Equatable, Sendable { case sse, completion }
    package let kind: Kind
    package let framing: Framing
    package let httpStatus: Int
    package let finishReason: String
    package let payloadDigest: Data
    package let payloadCount: Int
    /// Digest of actual parsed text, normalized only as the existing host
    /// summarizer normalizes it. No response body is persisted here.
    package let normalizedTextDigest: Data

    fileprivate init(kind: Kind, framing: Framing, status: Int, finishReason: String,
                     digest: Data, count: Int, text: String) {
        self.kind = kind
        self.framing = framing
        httpStatus = status
        self.finishReason = finishReason
        payloadDigest = digest
        payloadCount = count
        normalizedTextDigest = OrdinaryCompactionPhysicalEvidence.digest(
            Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
    }
}

/// Strict bounded shape verification for actual OpenAI-compatible ordinary
/// compaction response payloads. Unknown dialects are unverified rather than
/// silently converted into complete valid native/tool or final text evidence.
package enum OrdinaryCompactionTerminalVerifier {
    private typealias Terminal = OrdinaryCompactionVerifiedTerminal
    private static let maxPayloadBytes = 8 * 1024 * 1024
    private static let maxFrameBytes = 1 * 1024 * 1024
    private static let maxFrames = 32_768
    private static let maxCalls = 128

    /// - Input: actual complete SSE payloads, HTTP status and the decoded result.
    /// - Output: typed confirmed terminal only for matching complete, valid wire.
    /// - What: verify termination, reject in-band errors, ambiguities, omitted
    ///   calls and post-terminal payload; raw frames remain unmodified.
    /// - Dependencies: SSE payload chronology, strict JSON, native-call validation.
    package static func verifySSE(payloads: [String], status: Int, finishReason: String?,
                                  text: String, nativeCalls: [NativeToolCall],
                                  nativeProgress: Bool) -> OrdinaryCompactionVerifiedTerminal? {
        guard (200..<300).contains(status), !payloads.isEmpty, payloads.count <= maxFrames else { return nil }
        var state = ResponseState()
        var byteCount = 0
        for frame in payloads {
            let bytes = Data(frame.utf8)
            guard !bytes.isEmpty, bytes.count <= maxFrameBytes,
                  bytes.count <= maxPayloadBytes - byteCount else { return nil }
            byteCount += bytes.count
            if frame == "[DONE]" {
                guard state.finish != nil, !state.done else { return nil }
                state.done = true
                continue
            }
            guard !state.done, let value = strictJSON(bytes), state.ingest(value, complete: false) else { return nil }
        }
        guard let digestInput = try? JSONValue.array(payloads.map(JSONValue.string)).encoded() // best-effort: missing digest denies evidence.
        else { return nil }
        return state.terminal(framing: .sse, status: status, claimedFinish: finishReason, text: text,
            nativeCalls: nativeCalls, nativeProgress: nativeProgress,
            digest: OrdinaryCompactionPhysicalEvidence.digest(digestInput), count: payloads.count)
    }

    /// - Input: actual complete HTTP JSON response body/status and decoded result.
    /// - Output: typed confirmed terminal for exactly one complete answer.
    /// - What: reject malformed/native-incomplete or unknown non-compatible shapes.
    /// - Dependencies: strict JSON and exact result/native-call comparison.
    package static func verifyCompletion(body: Data, status: Int, finishReason: String?,
                                         text: String, nativeCalls: [NativeToolCall],
                                         nativeProgress: Bool) -> OrdinaryCompactionVerifiedTerminal? {
        guard (200..<300).contains(status), !body.isEmpty, body.count <= maxPayloadBytes,
              let value = strictJSON(body) else { return nil }
        var state = ResponseState()
        guard state.ingest(value, complete: true) else { return nil }
        return state.terminal(framing: .completion, status: status, claimedFinish: finishReason, text: text,
            nativeCalls: nativeCalls, nativeProgress: nativeProgress,
            digest: OrdinaryCompactionPhysicalEvidence.digest(body), count: 1)
    }

    private struct ResponseState {
        var finish: String?
        var done = false
        var text = ""
        var drafts: [Int: NativeDraft] = [:]
        var sawNative = false

        /// - Input: one decoded actual response payload and full-message flag.
        /// - Output: whether this exact frame is a valid continuation of prior state.
        /// - What: accept a single choice, or a usage-only SSE frame; no payload
        ///   after terminal, multiple choices, mixed formats or provider error.
        /// - Dependencies: JSON shape and message consumption.
        mutating func ingest(_ value: JSONValue, complete: Bool) -> Bool {
            guard let object = value.objectValue,
                  OrdinaryCompactionTerminalVerifier.nilOrNull(object["error"]),
                  OrdinaryCompactionTerminalVerifier.nilOrNull(object["message"]),
                  OrdinaryCompactionTerminalVerifier.nilOrNull(object["done_reason"]),
                  OrdinaryCompactionTerminalVerifier.nilOrNull(object["tool_calls"]),
                  OrdinaryCompactionTerminalVerifier.nilOrNull(object["function_call"]) else { return false }
            if OrdinaryCompactionTerminalVerifier.nilOrNull(object["choices"]) {
                return !complete && object["usage"]?.objectValue != nil
            }
            guard let choices = object["choices"]?.arrayValue else { return false }
            if choices.isEmpty {
                return !complete && object["usage"]?.objectValue != nil
            }
            guard choices.count == 1, let choice = choices[0].objectValue,
                  OrdinaryCompactionTerminalVerifier.nilOrZeroIndex(choice["index"]) else { return false }
            let delta = choice["delta"], message = choice["message"]
            if finish != nil {
                // Some compatible servers send one empty choice with final
                // usage instead of choices:[]. Never accept late payload.
                return !complete && object["usage"]?.objectValue != nil
                    && OrdinaryCompactionTerminalVerifier.nilOrNull(message)
                    && (OrdinaryCompactionTerminalVerifier.nilOrNull(delta) || delta?.objectValue?.isEmpty == true)
                    && OrdinaryCompactionTerminalVerifier.nilOrNull(choice["finish_reason"])
            }
            if complete, message?.objectValue == nil { return false }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(delta) && !OrdinaryCompactionTerminalVerifier.nilOrNull(message) { return false }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(message) {
                guard let payload = message?.objectValue, consume(payload, full: true) else { return false }
            } else if !OrdinaryCompactionTerminalVerifier.nilOrNull(delta) {
                guard !complete, let payload = delta?.objectValue, consume(payload, full: false) else { return false }
            }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(choice["finish_reason"]) {
                guard let reason = choice["finish_reason"]?.stringValue,
                      ["stop", "tool_calls", "length", "max_tokens", "max_output_tokens"].contains(reason)
                else { return false }
                finish = reason
            }
            return !complete || finish != nil
        }

        /// - Input: actual assistant message/delta dictionary and full-snapshot flag.
        /// - Output: false for dropped or ambiguous native/content shapes.
        /// - What: duplicate full snapshots replace exactly; deltas append.
        /// - Dependencies: text and native draft parser.
        mutating func consume(_ payload: [String: JSONValue], full: Bool) -> Bool {
            guard OrdinaryCompactionTerminalVerifier.nilOrNull(payload["role"]) || payload["role"]?.stringValue == "assistant",
                  OrdinaryCompactionTerminalVerifier.nilOrNull(payload["function_call"]) else { return false }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(payload["content"]) {
                guard let visible = OrdinaryCompactionTerminalVerifier.textContent(payload["content"]) else { return false }
                if full { text = visible } else { text += visible }
            }
            guard !OrdinaryCompactionTerminalVerifier.nilOrNull(payload["tool_calls"]) else { return true }
            guard let calls = payload["tool_calls"]?.arrayValue, calls.count <= OrdinaryCompactionTerminalVerifier.maxCalls else { return false }
            if calls.isEmpty { return true }
            sawNative = true
            if full { drafts = [:] }
            var seen = Set<Int>()
            for (position, raw) in calls.enumerated() {
                guard let object = raw.objectValue,
                      let index = OrdinaryCompactionTerminalVerifier.nativeIndex(object["index"], position: position, full: full, count: calls.count),
                      seen.insert(index).inserted else { return false }
                var draft = drafts[index] ?? NativeDraft()
                guard draft.ingest(object) else { return false }
                drafts[index] = draft
            }
            return true
        }

        /// - Input: observed result fields, framing, actual status and payload digest.
        /// - Output: terminal receipt only if raw reconstructed text/calls match exactly.
        /// - What: independent tool-only terminal evidence does not depend on
        ///   display text; output cap is physical acceptance, never final answer.
        /// - Dependencies: strict native drafts and exact UTF-8 equality.
        func terminal(framing: Terminal.Framing, status: Int, claimedFinish: String?, text actual: String,
                      nativeCalls: [NativeToolCall], nativeProgress: Bool,
                      digest: Data, count: Int) -> Terminal? {
            guard let finish, claimedFinish == finish, sawNative == nativeProgress,
                  actual.utf8.elementsEqual(text.utf8) else { return nil }
            let kind: Terminal.Kind
            if finish == "tool_calls" {
                guard sawNative, !drafts.isEmpty, OrdinaryCompactionTerminalVerifier.validNative(drafts, against: nativeCalls) else { return nil }
                kind = .nativeTools
            } else {
                guard !sawNative, drafts.isEmpty, nativeCalls.isEmpty,
                      !actual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                kind = finish == "stop" ? .textStop : .outputLimit
            }
            return .init(kind: kind, framing: framing, status: status, finishReason: finish,
                digest: digest, count: count, text: actual)
        }
    }

    private struct NativeDraft {
        var id: String?
        var name: String?
        var arguments = ""

        /// - Input: one native call payload in the real decoded stream/full body.
        /// - Output: false for conflicting ID/name, invalid fields or unknown type.
        /// - What: never synthesize IDs or ignore malformed argument fragments.
        /// - Dependencies: exact string comparison and ToolCallDelta compatibility.
        mutating func ingest(_ object: [String: JSONValue]) -> Bool {
            guard OrdinaryCompactionTerminalVerifier.nilOrNull(object["type"]) || object["type"]?.stringValue == "function" else { return false }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(object["id"]) {
                guard let value = object["id"]?.stringValue, !value.isEmpty,
                      id == nil || id?.utf8.elementsEqual(value.utf8) == true else { return false }
                id = value
            }
            if OrdinaryCompactionTerminalVerifier.nilOrNull(object["function"]) { return true }
            guard let function = object["function"]?.objectValue else { return false }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(function["name"]) {
                guard let value = function["name"]?.stringValue, !value.isEmpty,
                      name == nil || name?.utf8.elementsEqual(value.utf8) == true else { return false }
                name = value
            }
            if !OrdinaryCompactionTerminalVerifier.nilOrNull(function["arguments"]) {
                if let fragment = function["arguments"]?.stringValue { arguments += fragment }
                else if let value = function["arguments"], value.objectValue != nil { arguments += value.jsonText }
                else { return false }
            }
            return true
        }
    }

    /// - Input: accumulated actual native drafts and reported complete result.
    /// - Output: true only when all slots are present, IDs unique and arguments valid.
    /// - What: reject filtered/nameless/sparse/ambiguous calls or malformed JSON.
    /// - Dependencies: native draft evidence, exact UTF-8 and strictJSON.
    private static func validNative(_ drafts: [Int: NativeDraft], against calls: [NativeToolCall]) -> Bool {
        guard drafts.count == calls.count, !calls.isEmpty, calls.count <= maxCalls else { return false }
        var ids = Set<Data>()
        var uiIDs = Set<String>()
        for (index, call) in calls.enumerated() {
            guard let draft = drafts[index], let id = draft.id, let name = draft.name,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(Data(id.utf8)).inserted, uiIDs.insert(id).inserted, call.argumentSource == .native,
                  call.id.utf8.elementsEqual(id.utf8), call.name.utf8.elementsEqual(name.utf8),
                  call.arguments.utf8.elementsEqual(draft.arguments.utf8),
                  strictJSON(Data(draft.arguments.utf8))?.objectValue != nil else { return false }
        }
        return true
    }

    /// - Input: raw native index, position and exact message mode.
    /// - Output: bounded unambiguous native slot, or nil.
    /// - What: completion positions are ordered; SSE defaults to zero only for
    ///   a single fragment, never multiple ambiguous missing indices.
    /// - Dependencies: exact integer JSON value.
    private static func nativeIndex(_ value: JSONValue?, position: Int, full: Bool, count: Int) -> Int? {
        if full {
            if nilOrNull(value) { return position }
            guard let index = exactInt(value), index == position else { return nil }
            return index
        }
        if nilOrNull(value) { return count == 1 ? 0 : nil }
        guard let index = exactInt(value), (0..<maxCalls).contains(index) else { return nil }
        return index
    }

    /// - Input: optional raw content value.
    /// - Output: exact text for plain strings or known text blocks.
    /// - What: unsupported content dialect is unverified, not silently dropped.
    /// - Dependencies: JSONValue.
    private static func textContent(_ content: JSONValue?) -> String? {
        if let text = content?.stringValue { return text }
        guard let parts = content?.arrayValue else { return nil }
        var text = ""
        for part in parts {
            guard part["type"]?.stringValue == "text", let value = part["text"]?.stringValue else { return nil }
            text += value
        }
        return text
    }

    /// - Input: optional JSON field.
    /// - Output: true only if absent or explicit null.
    /// - What: do not confuse invalid values with omitted wire fields.
    /// - Dependencies: JSONValue.
    private static func nilOrNull(_ value: JSONValue?) -> Bool { value == nil || value == .null }

    /// - Input: optional choice index.
    /// - Output: true only for absent/null or exactly numeric zero.
    /// - What: reject unsupported alternative choices.
    /// - Dependencies: exactInt.
    private static func nilOrZeroIndex(_ value: JSONValue?) -> Bool {
        nilOrNull(value) || exactInt(value) == 0
    }

    /// - Input: optional JSON numeric field.
    /// - Output: exactly representable integer.
    /// - What: reject fractional, overflow and string index coercion.
    /// - Dependencies: Int(exactly:).
    private static func exactInt(_ value: JSONValue?) -> Int? {
        guard case .number(let number)? = value else { return nil }
        return Int(exactly: number)
    }

    /// - Input: actual raw UTF-8 JSON bytes.
    /// - Output: bounded parsed value only if no duplicate object keys were lost.
    /// - What: count lexical colons outside strings before decoding, compare to
    ///   decoded members and bound nesting; generic parsers can drop duplicates.
    /// - Dependencies: JSONValue parser and lexical count.
    private static func strictJSON(_ data: Data) -> JSONValue? {
        guard !data.isEmpty, data.count <= maxPayloadBytes, !data.contains(0),
              String(data: data, encoding: .utf8) != nil, let lexical = memberCount(data), let decoded = JSONValue.parsedIfJSON(data),
              members(decoded) == lexical else { return nil }
        return decoded
    }

    /// - Input: raw JSON bytes.
    /// - Output: object member colon count or nil for excessive nesting/unclosed string.
    /// - What: count only outside escaped JSON strings; the parser checks remaining syntax.
    /// - Dependencies: UTF-8 JSON byte grammar.
    private static func memberCount(_ data: Data) -> Int? {
        var quoted = false
        var escaped = false
        var depth = 0
        var colons = 0
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            switch byte {
            case 34: quoted = true
            case 123, 91:
                depth += 1
                if depth > 64 { return nil }
            case 125, 93:
                depth -= 1
                if depth < 0 { return nil }
            case 58: colons += 1
            default: break
            }
        }
        return !quoted && depth == 0 ? colons : nil
    }

    /// - Input: decoded bounded JSON value.
    /// - Output: total actual object member count including all nested arrays/objects.
    /// - What: detect collapsed duplicate keys by comparison with lexical evidence.
    /// - Dependencies: JSONValue.
    private static func members(_ value: JSONValue) -> Int {
        if let object = value.objectValue { return object.count + object.values.reduce(0) { $0 + members($1) } }
        if let array = value.arrayValue { return array.reduce(0) { $0 + members($1) } }
        return 0
    }
}
