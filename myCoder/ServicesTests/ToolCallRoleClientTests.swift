import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Роль «Вызов инструментов» (владелец 2026-12-13): модель вроде OpenRouter
/// scaledown/toolcall:free получает инструменты в формате OpenAI и отвечает
/// одним вызовом; разбор ответа и тело запроса проверяются здесь.
///
/// Входы: схемы инструментов и JSON в памяти. Выходы: вызов или nil.
@Suite("Tool-call role — native tools request and one-call answer")
struct ToolCallRoleClientTests {

    @Test("Argument names come from each tool's schema")
    func keys() {
        #expect(ToolCallRoleClient.keys(in: WebEmulatedTool.writeFile.argumentSchema) == ["path", "content"])
        #expect(ToolCallRoleClient.keys(in: WebEmulatedTool.gitInit.argumentSchema).isEmpty)
    }

    @Test("Request asks for exactly one call, list-argument tools left out")
    func body() throws {
        let data = try ToolCallRoleClient.requestBody(model: "scaledown/toolcall:free", prompt: "p")
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["tool_choice"] as? String == "required")
        let tools = try #require(json["tools"] as? [[String: Any]])
        let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        #expect(names.contains("write_file"))
        #expect(!names.contains("todo_write"))
        #expect(!names.contains("ask_user"))
    }

    @Test("One call is read from the answer, numbers become text")
    func parse() {
        let answer = #"""
        {"choices":[{"message":{"tool_calls":[{"type":"function","function":
        {"name":"read_file","arguments":"{\"path\":\"a.swift\",\"limit\":20}"}}]}}]}
        """#
        let call = ToolCallRoleClient.parseCall(from: Data(answer.utf8))
        #expect(call == WebToolCall(name: "read_file", arguments: ["path": "a.swift", "limit": "20"]))
    }

    @Test("Unknown tools and plain text answers give no call")
    func rejects() {
        let unknown = #"{"choices":[{"message":{"tool_calls":[{"function":{"name":"rm_rf","arguments":"{}"}}]}}]}"#
        #expect(ToolCallRoleClient.parseCall(from: Data(unknown.utf8)) == nil)
        let text = #"{"choices":[{"message":{"content":"hello"}}]}"#
        #expect(ToolCallRoleClient.parseCall(from: Data(text.utf8)) == nil)
        let cut = #"{"choices":[{"message":{"tool_calls":[{"function":{"name":"write_file","arguments":"{\"path\":\"x\""}}]}}]}"#
        #expect(ToolCallRoleClient.parseCall(from: Data(cut.utf8)) == nil)
    }

    @Test("The prompt carries the request and the announcement")
    func prompt() {
        let text = ToolCallRoleClient.prompt(userRequest: "fix a.swift", modelResponse: "I will now edit a.swift")
        #expect(text.contains("fix a.swift"))
        #expect(text.contains("I will now edit a.swift"))
        #expect(text.contains("exactly one tool call"))
    }
}
