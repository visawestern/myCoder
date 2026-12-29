import Foundation

/// Internal exact-wire mechanics for the bounded ordinary compaction fallback.
/// Does not choose a budget, dispatch a request, or claim provider token fit.
enum OrdinaryCompactionWire {
    typealias OutputReserve = OrdinaryContextCompactionPolicy.OutputReserve

    struct ParsedBody {
        var object: [String: JSONValue]
        let messages: [JSONValue]
    }

    private static let maximumRequestBodyBytes = 64 * 1024 * 1024

    /// - Input: the explicit reserve and the actual canonical body fields.
    /// - Output: true only for the serialized known maximum or an omitted maximum
    ///   with a separately known provider default.
    /// - What: refuse conflicting, absent or non-integer encoded reserves.
    /// - Dependencies: JSONValue numeric typing.
    static func reserveMatches(_ reserve: OutputReserve, object: [String: JSONValue]) -> Bool {
        guard object["max_output_tokens"] == nil else { return false }
        let sent = ["max_tokens", "max_completion_tokens"].compactMap { object[$0] }
        switch reserve {
        case .encodedMaximum(let tokens):
            guard tokens > 0, sent.count == 1,
                  case .number(let value) = sent[0], Int(exactly: value) == tokens else { return false }
            return true
        case .knownProviderDefault(let tokens): return tokens > 0 && sent.isEmpty
        case .unknown: return false
        }
    }

    /// - Input: the actual serialized Chat Completions body and exact sent model.
    /// - Output: its object and messages, or nil without modifying any bytes.
    /// - What: require the existing sorted JSONValue encoder's exact canonical
    ///   body; ambiguous, foreign-format or oversized bodies cannot be rewritten.
    /// - Dependencies: JSONValue.encoded and a private byte bound.
    static func parseCanonical(_ data: Data, expectedModel: Data) -> ParsedBody? {
        guard !data.isEmpty, data.count <= maximumRequestBodyBytes,
              let value = JSONValue.parsedIfJSON(data), let object = value.objectValue,
              let model = object["model"]?.stringValue, Data(model.utf8) == expectedModel,
              let messages = object["messages"]?.arrayValue, !messages.isEmpty,
              let encoded = try? value.encoded(), encoded == data else { return nil }
        return ParsedBody(object: object, messages: messages)
    }

    /// - Input: candidate individual encoded message values, existing array count and byte size.
    /// - Output: exact compact JSON array length, or nil if accounting overflows.
    /// - What: add real message encoding lengths and the array's commas.
    /// - Dependencies: JSONValue.encoded, checked arithmetic.
    static func measuredSourceBytes(_ batch: ArraySlice<JSONValue>, initial: Int,
                                            priorMessageCount: Int) -> Int? {
        var size = initial
        var hasPrevious = priorMessageCount > 0
        for message in batch {
            guard let bytes = try? message.encoded(),
                  let separated = add(size, hasPrevious ? 1 : 0),
                  let next = add(separated, bytes.count) else { return nil }
            size = next
            hasPrevious = true
        }
        return size
    }

    /// - Input: raw wire messages of one proposed completed group.
    /// - Output: false for orphan/split or ambiguous native tool exchanges.
    /// - What: each assistant call batch must be followed immediately by
    ///   all its exact result IDs; do not compact through a missing result.
    ///   Host capture must separately protect unresolved historical archives.
    /// - Dependencies: byte-exact call identifiers and typed JSON fields.
    static func completeNativeExchanges(_ batch: ArraySlice<JSONValue>) -> Bool {
        var pending = Set<Data>()
        for message in batch {
            guard let object = message.objectValue, let role = object["role"]?.stringValue,
                  ["user", "assistant", "tool"].contains(role) else { return false }
            if role == "tool" {
                guard object["tool_calls"] == nil || object["tool_calls"] == .null,
                      let id = object["tool_call_id"]?.stringValue, !id.isEmpty,
                      object["content"]?.stringValue != nil,
                      pending.remove(Data(id.utf8)) != nil else { return false }
                continue
            }
            guard pending.isEmpty, object["tool_call_id"] == nil || object["tool_call_id"] == .null
            else { return false }
            if let raw = object["tool_calls"], raw != .null {
                guard role == "assistant", let calls = raw.arrayValue else { return false }
                for call in calls {
                    guard let id = call["id"]?.stringValue, !id.isEmpty,
                          call["type"]?.stringValue == "function",
                          let name = call["function"]?["name"]?.stringValue, !name.isEmpty,
                          call["function"]?["arguments"]?.stringValue != nil,
                          pending.insert(Data(id.utf8)).inserted else { return false }
                }
            }
        }
        return pending.isEmpty
    }

    /// - Input: two nonnegative accounting values.
    /// - Output: their representable sum or nil.
    /// - What: refuse impossible arithmetic instead of wrapping budgets.
    /// - Dependencies: checked Int arithmetic.
    static func add(_ lhs: Int, _ rhs: Int) -> Int? {
        guard lhs >= 0, rhs >= 0 else { return nil }
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }

}

