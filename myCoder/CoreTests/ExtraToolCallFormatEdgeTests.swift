import Foundation
import Testing
@testable import MyCoderCore

/// Непокрытые ветви `ExtraToolCallFormatParsers`: ERNIE с JSON-телом,
/// bool/number аргументы, одинарные кавычки в KV и атрибутах, отказ от
/// неизвестных имён. Чистые регулярные парсеры, без сети/UI.
@Suite("Дополнительные форматы tool-call — граничные ветви")
struct ExtraToolCallFormatEdgeTests {

    @Test("ERNIE: JSON-тело без вложенного invoke → parseSingleCall")
    func ernieJSONBody() {
        let text = """
        <ernie:tool_call>{"name":"list_dir","args":{"path":"."}}</ernie:tool_call>
        """
        let calls = ExtraToolCallFormatParsers.parseErnieToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "list_dir")
        #expect(calls[0].arguments["path"] == ".")
    }

    @Test("ERNIE: несколько обёрток подряд")
    func ernieMultipleWrappers() {
        let text = """
        <ernie:tool_call>{"name":"read_file","args":{"path":"a"}}</ernie:tool_call>
        <ernie:tool_call>{"name":"list_dir","args":{"path":"b"}}</ernie:tool_call>
        """
        let calls = ExtraToolCallFormatParsers.parseErnieToolCalls(from: text)
        #expect(calls.count == 2)
    }

    @Test("ERNIE: пустой текст → нет вызовов")
    func ernieNoWrapper() {
        #expect(ExtraToolCallFormatParsers.parseErnieToolCalls(from: "просто текст").isEmpty)
    }

    @Test("tool_use: bool и number аргументы приводятся к строке")
    func toolUseBoolAndNumberArgs() {
        let text = """
        <tool_use name="run_command"><input>{"command":"echo","count":3,"verbose":true,"silent":false}</input></tool_use>
        """
        let calls = ExtraToolCallFormatParsers.parseToolUseCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].arguments["count"] == "3")
        #expect(calls[0].arguments["verbose"] == "true")
        #expect(calls[0].arguments["silent"] == "false")
    }

    @Test("tool_use: KV с одиночными кавычками и без кавычек")
    func toolUseKVQuotes() {
        let single = """
        <tool_use name="run_command"><input>command='echo hi' count=3</input></tool_use>
        """
        let calls = ExtraToolCallFormatParsers.parseToolUseCalls(from: single)
        #expect(calls.count == 1)
        #expect(calls[0].arguments["command"] == "echo hi")
        #expect(calls[0].arguments["count"] == "3")
    }

    @Test("tool_use: без input-элемента → вызов отбрасывается")
    func toolUseMissingInput() {
        let text = #"<tool_use name="run_command">no input here</tool_use>"#
        #expect(ExtraToolCallFormatParsers.parseToolUseCalls(from: text).isEmpty)
    }

    @Test("invoke / function_call: неизвестное имя → вызов отбрасывается")
    func unknownToolNameIgnored() {
        let invoke = #"<invoke name="unknown_tool"><parameter name="x">1</parameter></invoke>"#
        #expect(ExtraToolCallFormatParsers.parseAnthropicInvokeCalls(from: invoke).isEmpty)
        let fc = #"<function_call name="unknown_tool" arguments="{}"></function_call>"#
        #expect(ExtraToolCallFormatParsers.parseFunctionCallTagCalls(from: fc).isEmpty)
    }

    @Test("function_call: arguments в одиночных кавычках")
    func functionCallSingleQuotedJSON() {
        let text = "<function_call name='run_command' arguments='{\"command\":\"echo\"}'></function_call>"
        let calls = ExtraToolCallFormatParsers.parseFunctionCallTagCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].arguments["command"] == "echo")
    }

    @Test("function_call: битый JSON в arguments → fallback на вложенные param")
    func functionCallBrokenJSONFallsBack() {
        let text = """
        <function_call name="run_command" arguments="{broken">
          <parameter name="command">echo</parameter>
        </function_call>
        """
        let calls = ExtraToolCallFormatParsers.parseFunctionCallTagCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].arguments["command"] == "echo")
    }

    @Test("parseAll: ERNIE-вызов попадает в общий список")
    func parseAllIncludesErnie() {
        let text = #"<ernie:tool_call>{"name":"list_dir","args":{"path":"."}}</ernie:tool_call>"#
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.contains { $0.name == "list_dir" })
    }

    @Test("fence с диалектным блоком внутри: нет ложного issue «Nothing was executed»")
    func fenceWithDialectDoesNotReportIssue() {
        // Блок в ```tool, но тело — Hermes-Pro. Fence-парсер его не понимает,
        // диалектный парсер тут же исполняет. Issue «Nothing was executed»
        // в этом случае — ложь для модели.
        let text = "```tool\n<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}</tool_call>\n```"
        let parsed = WebToolProtocolEmulator.parseToolCallsWithIssues(from: text)
        #expect(parsed.calls.count == 1)
        #expect(parsed.issues.isEmpty,
                "ложный issue: \(parsed.issues.map(\.reason))")
    }
}
