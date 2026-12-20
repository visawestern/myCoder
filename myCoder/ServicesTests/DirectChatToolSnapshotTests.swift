import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Direct native tool snapshots and fragments")
struct DirectChatToolSnapshotTests {
    @Test("A complete message replaces a partial delta, preserving JSON value types")
    func completeSnapshotReplacesPendingArguments() throws {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"lookup","function":{"name":"lookup","arguments":"{\"old\":\""}}]}}]}"#)
        let complete = #"data: {"choices":[{"message":{"tool_calls":[{"id":"lookup","function":{"name":"lookup","arguments":{"code":"001","flags":[true,2,null],"meta":{"active":false}}}}]},"finish_reason":"tool_calls"}]}"#
        let observed = accumulator.ingest(complete)
        let update = try #require(observed)
        #expect(update.nativeCalls.count == 1)
        let call = try #require(accumulator.result().toolCalls.first)
        #expect(call.id == "lookup")
        #expect(call.name == "lookup")
        #expect(call.structuredArguments() == [
            "code": .string("001"),
            "flags": .array([.bool(true), .number(2), .null]),
            "meta": .object(["active": .bool(false)])
        ])
        #expect(accumulator.result().finishReason == "tool_calls")
    }

    @Test("Repeating full snapshots is idempotent and later snapshots replace stale positions")
    func repeatedAndReorderedSnapshots() throws {
        var accumulator = DirectChatStreamAccumulator()
        let first = #"data: {"choices":[{"message":{"tool_calls":[{"id":"first","function":{"name":"lookup","arguments":"{\"id\":\"a\"}"}},{"id":"second","function":{"name":"lookup","arguments":"{\"id\":\"b\"}"}}]}}]}"#
        #expect(accumulator.ingest(first) != nil)
        #expect(accumulator.ingest(first) == nil)
        #expect(accumulator.result().toolCalls.map { $0.structuredArguments()?["id"] }
            == [.string("a"), .string("b")])

        let second = #"data: {"choices":[{"message":{"tool_calls":[{"id":"second","function":{"name":"lookup","arguments":{"id":"b"}}}]}}]}"#
        #expect(accumulator.ingest(second) != nil)
        let calls = accumulator.result().toolCalls
        #expect(calls.map(\.id) == ["second"])
        let call = try #require(calls.first)
        #expect(call.structuredArguments() == ["id": .string("b")])
    }

    @Test("Text-only, empty and unidentifiable complete messages do not discard actual fragments")
    func ordinaryFragmentsStillAppend() throws {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"lookup","function":{"name":"lookup","arguments":"{\"id\":\""}}]}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"content":"working"}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"tool_calls":[]}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"tool_calls":[{"function":{"arguments":"{}"}}]}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"001\"}"}}]},"finish_reason":"tool_calls"}]}"#)
        let call = try #require(accumulator.result().toolCalls.first)
        #expect(call.structuredArguments() == ["id": .string("001")])
        #expect(accumulator.content == "working")
    }
}
