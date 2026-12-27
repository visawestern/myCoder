import Foundation

/// Values present in one provider usage event, not an inferred hit, a bill,
/// or an aggregate across sends. Missing, malformed and conflicting != zero.
package struct ProviderCacheUsageEvidence: Equatable, Sendable {
    package let promptTokens: Int?
    package let cacheReadTokens: Int?
    package let costUSD: Double?

    package var hasReportedValue: Bool {
        promptTokens != nil || cacheReadTokens != nil || costUSD != nil
    }

    /// - Input: one provider usage object.
    /// - Output: immutable counts/cost from that object only.
    /// - What: handles the documented Chat Completions and DeepSeek cache-read
    ///   fields. A duplicated report is evidence only if both agree.
    /// - Dependencies: JSONValue, UsageCostSafety.
    package init(usage: [String: JSONValue]) {
        let rawPrompt = usage["prompt_tokens"]
        let prompt = rawPrompt.flatMap(Self.exactTokenCount)
        promptTokens = prompt
        costUSD = UsageCostSafety.sanitized(usage["cost_usd"]?.doubleValue)

        // A null details object means the optional canonical breakdown was not
        // supplied, not a zero count. An independently valid explicit alias
        // can still be evidence; a malformed non-null container cannot.
        let rawDetails = usage["prompt_tokens_details"]
        if let rawDetails, rawDetails != .null, rawDetails.objectValue == nil {
            cacheReadTokens = nil
            return
        }
        let details = rawDetails?.objectValue?["cached_tokens"]
        let deepSeekHit = usage["prompt_cache_hit_tokens"]
        let counts = [details, deepSeekHit].compactMap { $0 }
        guard let first = counts.first.flatMap(Self.exactTokenCount),
              counts.allSatisfy({ Self.exactTokenCount($0) == first }),
              rawPrompt == nil || prompt.map({ first <= $0 }) == true else {
            cacheReadTokens = nil
            return
        }
        cacheReadTokens = first
    }

    /// - Input: numeric JSON value or a gateway's decimal integer string.
    /// - Output: exact nonnegative safe integer, including zero.
    /// - What: rejects truncation, booleans and numbers outside the exact JSON
    ///   integer interval (the existing JSONValue wire stores numbers as Double).
    /// - Dependencies: JSONValue, Int(exactly:).
    private static func exactTokenCount(_ value: JSONValue) -> Int? {
        let maximum: Int = 9_007_199_254_740_991
        switch value {
        case .number(let number):
            guard let count = Int(exactly: number), (0...maximum).contains(count) else { return nil }
            return count
        case .string(let text):
            guard let count = Int(text), (0...maximum).contains(count) else { return nil }
            return count
        default:
            return nil
        }
    }
}

/// Each row refers to exactly one captured wire event. It is not a unique
/// request tally: a provider can send several events with the same response ID.
package struct CapturedProviderCacheUsage: Equatable, Sendable {
    package let eventNumber: Int
    package let responseID: String?
    package let usage: ProviderCacheUsageEvidence
}

package enum CapturedProviderCacheUsageReader {
    private static let maximumEvents = 128
    private static let maximumEventBytes = 64 * 1024
    private static let maximumRows = 8

    /// - Input: raw captured wire events of the same message, never the fallback answer text.
    /// - Output: a bounded, chronologically ordered suffix of actual reports.
    /// - What: decodes each selected event independently. Does not recover
    ///   a missing response ID from other events or carry metrics across them.
    /// - Dependencies: ChatCompletionChunk, CapturedProviderCacheUsage.
    package static func recentReports(events: [String]?) -> [CapturedProviderCacheUsage] {
        guard let events else { return [] }
        var result: [CapturedProviderCacheUsage] = []
        for index in events.indices.suffix(maximumEvents).reversed() {
            guard let row = report(in: events[index], eventNumber: index + 1) else { continue }
            result.append(row)
            if result.count == maximumRows { break }
        }
        return Array(result.reversed())
    }

    /// - Input: one captured JSON/SSE payload and its 1-based position.
    /// - Output: receipt or nil when no facts could be read.
    /// - What: reads only bounded provider envelopes, not JSON quoted in model content.
    /// - Dependencies: JSONDecoder, ChatCompletionChunk, ProviderCacheUsageEvidence.
    private static func report(in event: String, eventNumber: Int) -> CapturedProviderCacheUsage? {
        guard event.utf8.prefix(maximumEventBytes + 1).count <= maximumEventBytes else { return nil }
        var payload = event.drop(while: \.isWhitespace)
        if payload.hasPrefix("data:") {
            payload = payload.dropFirst("data:".count).drop(while: \.isWhitespace)
        }
        guard payload.first == "{" else { return nil }
        let json: JSONValue
        do {
            json = try JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8))
        } catch {
            // Raw inspection can contain truncated/foreign diagnostics. This is
            // absence of evidence, not a new error worth exposing to the user.
            return nil
        }
        // ProviderError intentionally tolerates malformed wire fields. In this
        // diagnostic projection, any non-null raw error field (even if that
        // decoder could not construct a ProviderError) makes the event ineligible.
        guard let rawCount = rawMemberCount(in: payload),
              allMembersSurvived(json, rawCount: rawCount),
              let object = json.objectValue,
              object["error"] == nil || object["error"] == .null,
              let chunk = ChatCompletionChunk(json: json),
              chunk.error == nil,
              let usage = chunk.usage?.recordedCacheUsage, usage.hasReportedValue else { return nil }
        return CapturedProviderCacheUsage(
            eventNumber: eventNumber, responseID: responseID(in: chunk), usage: usage
        )
    }

    /// - Input: a bounded, JSONDecoder-validated raw event.
    /// - Output: number of object member delimiters, or nil for a trailing comma.
    /// - What: count before dictionary key collapse, ignoring structural bytes inside
    ///   strings. Even irrelevant duplicate keys make the observation ambiguous.
    /// - Dependencies: JSON structural UTF-8 bytes.
    private static func rawMemberCount(in payload: Substring) -> Int? {
        var count = 0
        var quoted = false, escaped = false
        var previousStructuralByte: UInt8?
        for byte in payload.utf8 {
            if quoted {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { quoted = false }
                continue
            }
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
            if (byte == 0x7D || byte == 0x5D), previousStructuralByte == 0x2C { return nil }
            previousStructuralByte = byte
            if byte == 0x22 { quoted = true }
            if byte == 0x3A { count += 1 }
        }
        return count
    }

    /// - Input: the decoded event and its unquoted raw member count.
    /// - Output: true if every raw member survived dictionary decoding.
    /// - What: detect collapsed keys including escaped-equivalent names and
    ///   nested arrays/objects. No raw keys or values are retained or exposed.
    /// - Dependencies: JSONValue and the event byte bound.
    private static func allMembersSurvived(_ root: JSONValue, rawCount: Int) -> Bool {
        var remaining = rawCount
        var pending = [root]
        while let value = pending.popLast() {
            switch value {
            case .object(let object):
                guard object.count <= remaining else { return false }
                remaining -= object.count
                pending.append(contentsOf: object.values)
            case .array(let array):
                pending.append(contentsOf: array)
            default:
                break
            }
        }
        return remaining == 0
    }

    /// - Input: decoded envelope for the event containing the report.
    /// - Output: its exact bounded ASCII identifier, or nil.
    /// - What: keeps only a small display-safe identifier token; never substitutes a retry/model/turn ID.
    /// - Dependencies: ChatCompletionChunk.extra.
    private static func responseID(in chunk: ChatCompletionChunk) -> String? {
        guard let id = chunk.extra["id"]?.stringValue,
              !id.isEmpty, id.utf8.count <= 96,
              id.utf8.allSatisfy({ scalar in
                  switch scalar {
                  case 45, 46, 58, 95, 48...57, 65...90, 97...122: true
                  default: false
                  }
              }) else { return nil }
        return id
    }
}
