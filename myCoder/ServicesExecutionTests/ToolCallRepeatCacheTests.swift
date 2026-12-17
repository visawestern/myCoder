import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

/// Кэш повторов внутри одного хода (токен-экономия, owner 2026-12-08):
/// идентичный вызов, уже успешно выполненный в этом ходе без промежуточной
/// мутации, не запускается второй раз — возвращается сохранённый результат.
@Suite("Tool-call repeat cache — без повторных запусков в одном ходе")
struct ToolCallRepeatCacheTests {

    @Test("одинаковый вызов находится в кэше")
    func identicalCallHitsCache() {
        var cache = ToolCallRepeatCache()
        let call = WebToolCall(name: "read_file", arguments: ["path": "a.md"])
        cache.record(call: call, result: "hello")
        #expect(cache.cachedResult(for: call) == "hello")
    }

    @Test("алиасы и порядки аргументов дают один ключ")
    func aliasesShareKey() {
        #expect(ToolCallRepeatCache.key(
            for: WebToolCall(name: "Bash", arguments: ["command": "ls", "background": "true"]))
            == ToolCallRepeatCache.key(
                for: WebToolCall(name: "run_command", arguments: ["background": "true", "command": "ls"])))
    }

    @Test("команды, ожидание, сеть и ошибки не кэшируются (F25)")
    func nonIdempotentCallsAndErrorsAreNotCached() {
        var cache = ToolCallRepeatCache()
        let calls = [
            WebToolCall(name: "run_command", arguments: ["command": "date"]),
            WebToolCall(name: "wait_background", arguments: ["id": "1"]),
            WebToolCall(name: "web_fetch", arguments: ["url": "https://example.com"]),
        ]
        for call in calls {
            cache.record(call: call, result: "output")
            #expect(cache.cachedResult(for: call) == nil)
        }
        let read = WebToolCall(name: "read_file", arguments: ["path": "missing.md"])
        cache.record(call: read, result: "error: cannot read missing.md")
        #expect(cache.cachedResult(for: read) == nil)
    }

    @Test("другой аргумент — другой ключ")
    func differentArgsMiss() {
        var cache = ToolCallRepeatCache()
        cache.record(call: WebToolCall(name: "read_file", arguments: ["path": "a.md"]), result: "A")
        #expect(cache.cachedResult(
            for: WebToolCall(name: "read_file", arguments: ["path": "b.md"])) == nil)
    }

    @Test("мутация между повторами инвалидирует кэш")
    func mutationInvalidates() {
        var cache = ToolCallRepeatCache()
        let read = WebToolCall(name: "read_file", arguments: ["path": "a.md"])
        cache.record(call: read, result: "before")
        cache.record(call: WebToolCall(name: "write_file",
                                       arguments: ["path": "a.md", "content": "new"]), result: "ok")
        #expect(cache.cachedResult(for: read) == nil)
    }

    @Test("ask_user никогда не кэшируется")
    func askUserNeverCached() {
        var cache = ToolCallRepeatCache()
        let ask = WebToolCall(name: "ask_user", arguments: ["question": "q", "options": "a,b"])
        cache.record(call: ask, result: "answer")
        #expect(cache.cachedResult(for: ask) == nil)
    }
}
