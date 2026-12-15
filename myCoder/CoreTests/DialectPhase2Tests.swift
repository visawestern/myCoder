import Testing
import Foundation
@testable import MyCoderCore

/// Фаза 2 матрицы диалектов: Kimi K2 спецтокены и Hermes-2-Pro
/// `<tool_call>{json}</tool_call>` — конформные фикстуры.
@Suite("Dialects phase 2 — Kimi K2 и Hermes-Pro")
struct DialectPhase2Tests {

    @Test("Kimi K2: один вызов с префиксом functions. и индексом")
    func kimiSingle() {
        let text = """
        Сейчас посмотрю файл.
        <|tool_calls_section_begin|><|tool_call_begin|>functions.read_file:0<|tool_call_argument_begin|>{"path": "a.md"}<|tool_call_end|><|tool_calls_section_end|>
        """
        let calls = ExtraToolCallFormatParsers.parseKimiK2Calls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "read_file")
        #expect(calls.first?.arguments["path"] == "a.md")
    }

    @Test("Kimi K2: несколько вызовов, вложенные аргументы, id-суффикс")
    func kimiMultipleNested() {
        let text = """
        <|tool_calls_section_begin|><|tool_call_begin|>functions.write_file:0<|tool_call_argument_begin|>{"path": "x.json", "content": {"a": [1, 2]}}<|tool_call_end|><|tool_call_begin|>functions.grep:call_7f3<|tool_call_argument_begin|>
        {"pattern": "needle", "path": "."}
        <|tool_call_end|><|tool_calls_section_end|>
        """
        let calls = ExtraToolCallFormatParsers.parseKimiK2Calls(from: text)
        #expect(calls.count == 2)
        #expect(calls[0].name == "write_file")
        #expect(calls[0].arguments["path"] == "x.json")
        #expect(calls[0].arguments["content"]?.contains("\"a\"") == true)
        #expect(calls[1].name == "grep")
        #expect(calls[1].arguments["pattern"] == "needle")
    }

    @Test("Kimi K2: голое имя без префикса")
    func kimiBareName() {
        let text = "<|tool_call_begin|>list_dir<|tool_call_argument_begin|>{}<|tool_call_end|>"
        let calls = ExtraToolCallFormatParsers.parseKimiK2Calls(from: text)
        #expect(calls.first?.name == "list_dir")
    }

    @Test("Hermes-Pro: pretty JSON, arguments строкой, вложенные объекты")
    func hermesProForms() {
        let text = """
        Проза до.
        <tool_call>
        {
          "name": "write_file",
          "arguments": {"path": "b.md", "content": "hi"}
        }
        </tool_call>
        Между.
        <tool_call>{"name": "read_file", "arguments": "{\\"path\\": \\"b.md\\"}"}</tool_call>
        """
        let calls = ExtraToolCallFormatParsers.parseHermesProCalls(from: text)
        #expect(calls.count == 2)
        #expect(calls[0].name == "write_file")
        #expect(calls[0].arguments["content"] == "hi")
        #expect(calls[1].name == "read_file")
        #expect(calls[1].arguments["path"] == "b.md")
    }

    @Test("Hermes-Pro: name/args форма не перехватывается этим парсером")
    func hermesProSkipsNameArgsForm() {
        let text = "<tool_call><name>read_file</name><args>{\"path\": \"c.md\"}</args></tool_call>"
        let calls = ExtraToolCallFormatParsers.parseHermesProCalls(from: text)
        #expect(calls.isEmpty)
    }

    @Test("полный конвейер: Kimi + Hermes-Pro находятся, дубль в двух диалектах схлопывается")
    func pipelineIntegrationAndDedup() {
        let kimi = "<|tool_call_begin|>functions.read_file:0<|tool_call_argument_begin|>{\"path\": \"dup.md\"}<|tool_call_end|>"
        let hermesDup = "<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"dup.md\"}}</tool_call>"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: kimi + "\n" + hermesDup)
        let reads = calls.filter { WebToolProtocolEmulator.canonicalized($0).name == "read_file" }
        #expect(reads.count == 1)
    }

    @Test("санитайзер убирает Kimi-секцию из видимого текста целиком")
    func kimiStrippedFromVisibleText() {
        let text = """
        Смотрю файл.
        <|tool_calls_section_begin|><|tool_call_begin|>functions.read_file:0<|tool_call_argument_begin|>{"path": "a.md"}<|tool_call_end|><|tool_calls_section_end|>
        Готово.
        """
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible.contains("Смотрю файл"))
        #expect(visible.contains("Готово"))
        #expect(!visible.contains("tool_call_begin"))
        #expect(!visible.contains("tool_calls_section"))
        #expect(!visible.contains("read_file:0"))
        #expect(!visible.contains("<|"))
    }
}
