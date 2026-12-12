import Testing
import Foundation
@testable import myCoder

/// Qwen «пишет что попало» (owner 2026-12-12): допуски Qwen3-Coder,
/// Qwen-Agent `✿FUNCTION✿` и OpenAI-обёртка в content.
@MainActor
@Suite("Инструменты — диалекты Qwen")
struct QwenDialectTests {

    @Test("Qwen3-Coder: потерянный </parameter> перед следующим параметром")
    func missingParameterCloseBeforeNext() {
        let text = """
        <tool_call>
        <function=grep>
        <parameter=pattern>
        func main
        <parameter=path>
        src
        </parameter>
        </function>
        </tool_call>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        let grep = calls.first { WebToolProtocolEmulator.canonicalized($0).name == "grep" }
        #expect(grep?.arguments["pattern"] == "func main")
        #expect(grep?.arguments["path"] == "src")
    }

    @Test("Qwen3-Coder: последний параметр без </parameter> перед </function>")
    func missingParameterCloseBeforeFunctionClose() {
        let text = "<function=read_file><parameter=path>a.md</function>"
        let calls = ExtraToolCallFormatParsers.parseGLMFunctionCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.arguments["path"] == "a.md")
    }

    @Test("Qwen3-Coder: два вызова подряд без </function> между ними")
    func missingFunctionCloseBetweenCalls() {
        let text = """
        <function=read_file><parameter=path>a.md</parameter>
        <function=read_file><parameter=path>b.md</parameter></function>
        """
        let calls = ExtraToolCallFormatParsers.parseGLMFunctionCalls(from: text)
        #expect(calls.map { $0.arguments["path"] } == ["a.md", "b.md"])
    }

    @Test("Незакрытый блок с закрытыми параметрами в конце ответа исполняется")
    func unclosedBlockWithClosedParametersParses() {
        let text = "Сейчас прочитаю.\n<function=read_file>\n<parameter=path>a.md</parameter>\n"
        let calls = ExtraToolCallFormatParsers.parseGLMFunctionCalls(from: text)
        #expect(calls.first?.arguments["path"] == "a.md")
    }

    @Test("Обрыв стрима внутри значения не даёт полный вызов")
    func truncatedParameterIsNotExecuted() {
        let text = "<function=write_file><parameter=path>a.md</parameter><parameter=content>первая строка\nвтор"
        #expect(ExtraToolCallFormatParsers.parseGLMFunctionCalls(from: text).isEmpty)
        #expect(!GLMParameterLogic.allParametersClosed(in: "<parameter=path>a.md</param"))
    }

    @Test("Qwen-Agent ✿FUNCTION✿/✿ARGS✿ парсится и вычищается из текста")
    func qwenAgentFormat() {
        let text = """
        Посмотрю файл.
        ✿FUNCTION✿: read_file
        ✿ARGS✿: {"path": "a.md", "limit": 20}
        ✿RESULT✿: выдуманный результат
        """
        let calls = ExtraToolCallFormatParsers.parseQwenAgentCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "read_file")
        #expect(calls.first?.arguments["path"] == "a.md")
        #expect(calls.first?.arguments["limit"] == "20")
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible.contains("Посмотрю файл."))
        #expect(!visible.contains("✿"))
        #expect(!visible.contains("a.md"))
    }

    @Test("Qwen-Agent с обрезанным JSON не исполняется")
    func qwenAgentTruncatedIsSkipped() {
        let text = "✿FUNCTION✿: read_file\n✿ARGS✿: {\"path\": \"a.m"
        #expect(ExtraToolCallFormatParsers.parseQwenAgentCalls(from: text).isEmpty)
        #expect(ToolProtocolStripping.visibleText(from: text).isEmpty)
    }

    @Test("OpenAI-обёртка function{name,arguments} в content разворачивается")
    func openAIWrappedCall() {
        let json = #"{"type": "function", "function": {"name": "read_file", "arguments": "{\"path\": \"a.md\"}"}}"#
        let call = WebToolProtocolEmulator.parseSingleCall(json)
        #expect(call?.name == "read_file")
        #expect(call?.arguments["path"] == "a.md")
    }

    @Test("Блок <function=…> закрытый </tool_call> не съедает прозу после себя")
    func functionClosedByToolCallKeepsProse() {
        let text = "<function=read_file><parameter=path>a.md</parameter></tool_call>\nГотово."
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible.contains("Готово."))
        #expect(!visible.contains("a.md"))
    }
}
