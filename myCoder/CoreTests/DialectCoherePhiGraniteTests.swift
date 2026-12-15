import Testing
import Foundation
@testable import MyCoderCore

/// Фаза 2: Cohere Command (START_ACTION JSON list), Phi (functools[…]),
/// Granite 4.2 (JSON и XML формы) — по эталонным парсерам vLLM.
@Suite("Dialects — Cohere / Phi / Granite")
struct DialectCoherePhiGraniteTests {

    @Test("Cohere: START_ACTION со списком вызовов")
    func cohereActionList() {
        let text = """
        <|START_RESPONSE|>Смотрю файлы.<|END_RESPONSE|>
        <|START_ACTION|>
        [{"tool_name": "read_file", "parameters": {"path": "a.md"}}, {"tool_name": "grep", "parameters": {"pattern": "x", "path": "."}}]
        <|END_ACTION|>
        """
        let calls = ExtraToolCallFormatParsers.parseCohereActionCalls(from: text)
        #expect(calls.count == 2)
        #expect(calls[0].name == "read_file")
        #expect(calls[0].arguments["path"] == "a.md")
        #expect(calls[1].name == "grep")
        #expect(calls[1].arguments["pattern"] == "x")
    }

    @Test("Cohere: одиночный объект вместо списка")
    func cohereActionSingle() {
        let text = "<|START_ACTION|>{\"tool_name\": \"list_dir\", \"parameters\": {}}<|END_ACTION|>"
        let calls = ExtraToolCallFormatParsers.parseCohereActionCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "list_dir")
    }

    @Test("Cohere: полный конвейер и стрип тегов каналов из текста")
    func coherePipelineAndStrip() {
        let text = """
        <|START_RESPONSE|>Смотрю.<|END_RESPONSE|>
        <|START_ACTION|>[{"tool_name": "read_file", "parameters": {"path": "a.md"}}]<|END_ACTION|>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.contains { WebToolProtocolEmulator.canonicalized($0).name == "read_file" })
        let visible = ToolProtocolStripping.visibleText(from: text)
        #expect(visible.contains("Смотрю"))
        #expect(!visible.contains("START_ACTION"))
        #expect(!visible.contains("END_ACTION"))
        #expect(!visible.contains("START_RESPONSE"))
        #expect(!visible.contains("<|"))
    }

    @Test("Phi: functools[список вызовов] с parameters и arguments")
    func phiFunctools() {
        let text = """
        Посмотрю файл.
        functools[{"name": "read_file", "parameters": {"path": "a.md"}}, {"name": "list_dir", "arguments": {"path": "."}}]
        """
        let calls = ExtraToolCallFormatParsers.parsePhiFunctoolsCalls(from: text)
        #expect(calls.count == 2)
        #expect(calls[0].name == "read_file")
        #expect(calls[0].arguments["path"] == "a.md")
        #expect(calls[1].name == "list_dir")
    }

    @Test("Phi: скобки и кавычки внутри строк аргументов не рвут границу")
    func phiFunctoolsNestedBrackets() {
        let text = #"functools[{"name": "write_file", "parameters": {"path": "x.md", "content": "a ] b [ c"}}]"#
        let calls = ExtraToolCallFormatParsers.parsePhiFunctoolsCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].arguments["content"] == "a ] b [ c")
    }

    @Test("Granite 4.2: JSON-форма tool_call (Hermes-Pro путь)")
    func graniteJSONForm() {
        let text = "<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"g.md\"}}</tool_call>"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.contains { WebToolProtocolEmulator.canonicalized($0).name == "read_file" })
    }

    @Test("Granite 4.2: XML-форма function/parameter внутри tool_call")
    func graniteXMLForm() {
        let text = "<tool_call><function=read_file><parameter=path>g.md</parameter></function></tool_call>"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        let reads = calls.filter { WebToolProtocolEmulator.canonicalized($0).name == "read_file" }
        #expect(reads.count == 1)
        #expect(reads.first?.arguments["path"] == "g.md")
    }
}
