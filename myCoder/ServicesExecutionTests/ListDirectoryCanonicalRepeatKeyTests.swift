import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServicesExecution

@Suite("Repeat cache uses byte-exact validated path identities")
struct ListDirectoryCanonicalRepeatKeyTests {

    @Test("Canonical Unicode-equivalent spellings cannot replay or overwrite each other's result",
          arguments: ["list_dir", "read_file"])
    func distinctPathBytesRemainDistinct(tool: String) {
        var cache = ToolCallRepeatCache()
        let first = WebToolCall(name: tool, arguments: ["path": "caf\u{00e9}"])
        let second = WebToolCall(name: tool, arguments: ["path": "cafe\u{0301}"])
        #expect(Data(ToolCallRepeatCache.key(for: first).utf8) !=
                Data(ToolCallRepeatCache.key(for: second).utf8))
        cache.record(call: first, result: "FIRST_SYNTHETIC")
        #expect(cache.cachedResult(for: second) == nil)
        cache.record(call: second, result: "SECOND_SYNTHETIC")
        #expect(cache.cachedResult(for: first) == "FIRST_SYNTHETIC")
        #expect(cache.cachedResult(for: second) == "SECOND_SYNTHETIC")
        cache.record(call: WebToolCall(name: "write_file", arguments: ["path":"fixture", "content":"new"]),
                     result: "ok")
        #expect(cache.cachedResult(for: first) == nil)
        #expect(cache.cachedResult(for: second) == nil)
    }

    @Test("Accepted list_dir aliases and intentional omitted root reuse exact matching results")
    func equivalentAliasesReplayOneIdentity() {
        var cache = ToolCallRepeatCache()
        let path = "โฟลเดอร์ 'literal'"
        let first = WebToolCall(name: "LS", arguments: ["folder": path])
        let second = WebToolCall(name: "list_dir", arguments: ["path": path])
        #expect(Data(ToolCallRepeatCache.key(for: first).utf8) ==
                Data(ToolCallRepeatCache.key(for: second).utf8))
        cache.record(call: first, result: "SYNTHETIC_ALIASED")
        #expect(cache.cachedResult(for: second) == "SYNTHETIC_ALIASED")
        let omitted = WebToolCall(name: "list_dir", arguments: [:])
        let explicit = WebToolCall(name: "LS", arguments: ["directory": "."])
        #expect(Data(ToolCallRepeatCache.key(for: omitted).utf8) ==
                Data(ToolCallRepeatCache.key(for: explicit).utf8))
        cache.record(call: omitted, result: "SYNTHETIC_ROOT")
        #expect(cache.cachedResult(for: explicit) == "SYNTHETIC_ROOT")
    }
}
