import Testing
import Foundation
@testable import MyCoderCore

@Suite("Нативные tool_calls (книга, п. 2.1)")
struct NativeToolCallTests {

    /// - Input: массив `tool_calls` как JSON.
    /// - Output: типизированные куски вызовов.
    /// - What: тесты пишут куски так, как их шлёт провайдер.
    /// - Dependencies: `ToolCallDelta`.
    private func deltas(_ json: JSONValue) -> [ToolCallDelta] {
        (json.arrayValue ?? []).compactMap(ToolCallDelta.init(json:))
    }

    @Test("Аргументы, пришедшие кусками, склеиваются в один вызов")
    func chunksAreConcatenated() {
        var acc = NativeToolCallAccumulator()
        acc.ingest(deltas([["index": 0, "id": "call_1", "type": "function",
                     "function": ["name": "write_file", "arguments": "{\"path\":\"a.t"]]]))
        acc.ingest(deltas([["index": 0, "function": ["arguments": "xt\",\"content\":\"hi\"}"]]]))
        let calls = acc.completeCalls()
        #expect(calls.count == 1)
        #expect(calls[0].id == "call_1")
        #expect(calls[0].name == "write_file")
        #expect(calls[0].arguments == "{\"path\":\"a.txt\",\"content\":\"hi\"}")
        #expect(calls[0].emulatedArguments() == ["path": "a.txt", "content": "hi"])
    }

    @Test("Два параллельных вызова с разными index не смешиваются")
    func parallelCallsStaySeparate() {
        var acc = NativeToolCallAccumulator()
        acc.ingest(deltas([
            ["index": 0, "id": "c0", "function": ["name": "read_file", "arguments": "{\"path\":"]],
            ["index": 1, "id": "c1", "function": ["name": "list_dir", "arguments": "{\"path\":"]],
        ]))
        acc.ingest(deltas([
            ["index": 1, "function": ["arguments": "\".\"}"]],
            ["index": 0, "function": ["arguments": "\"a.swift\"}"]],
        ]))
        let calls = acc.completeCalls()
        #expect(calls.map(\.id) == ["c0", "c1"])
        #expect(calls.map(\.name) == ["read_file", "list_dir"])
        #expect(calls[0].emulatedArguments() == ["path": "a.swift"])
        #expect(calls[1].emulatedArguments() == ["path": "."])
    }

    @Test("Пустые слоты index и вызовы без имени отбрасываются")
    func incompleteCallsDropped() {
        var acc = NativeToolCallAccumulator()
        acc.ingest(deltas([["index": 2, "id": "c2", "function": ["arguments": "{}"]]]))
        #expect(acc.completeCalls().isEmpty)
    }

    @Test("Битые аргументы не роняют исполнение: пустой словарь")
    func invalidArguments() {
        let call = NativeToolCall(id: "c", name: "write_file", arguments: "{not json")
        #expect(call.emulatedArguments().isEmpty)
    }

    @Test("Числовые и булевы аргументы приводятся к строке")
    func nonStringArguments() {
        let call = NativeToolCall(id: "c", name: "read_file",
                                  arguments: "{\"path\":\"a.swift\",\"offset\":10,\"limit\":true}")
        #expect(call.emulatedArguments() == ["path": "a.swift", "offset": "10", "limit": "true"])
    }

    @Test("Схема нативного инструмента: обязательные параметры строковые")
    func nativeSchema() throws {
        let schema = WebToolNativeSchema.schema(for: .writeFile)
        #expect(schema["name"] as? String == "write_file")
        let parameters = try #require(schema["parameters"] as? [String: Any])
        let required = try #require(parameters["required"] as? [String])
        #expect(required.contains("path"))
        #expect(required.contains("content"))
        let properties = try #require(parameters["properties"] as? [String: [String: String]])
        #expect(properties["path"]?["type"] == "string")
        #expect(properties["content"]?["type"] == "string")
    }

    @Test("Имена свойств читаются из шаблона аргументов")
    func propertyNames() {
        #expect(WebToolNativeSchema.propertyNames(from: "{\"path\": \"<p>\", \"content\": \"<c>\"}")
                == ["path", "content"])
        #expect(WebToolNativeSchema.propertyNames(from: "{}").isEmpty)
    }

    @Test("Список tools содержит запись на каждый инструмент")
    func toolsList() {
        let list = WebToolNativeSchema.tools(for: [.readFile, .writeFile])
        #expect(list.count == 2)
        #expect(list.allSatisfy { $0["type"] as? String == "function" })
    }
}
