import Testing
import Foundation
@testable import MyCoderCore

/// Сюрпризы форматов вызовов инструментов, которые модели эмитят в тексте
/// ответа помимо наших ```tool-блоков. Каждый формат покрыт отдельным тестом,
/// чтобы ни один из них снова не «завис» неисполненным (live-дефект
/// 2026-11-09: DSML-блок в чате не исполнялся).
@MainActor
@Suite("Инструменты — дополнительные форматы вызовов")
struct ExtraToolCallFormatParsersTests {

    private func args(_ call: WebToolCall, _ key: String) -> String? {
        call.arguments[key]
    }

    // MARK: - Anthropic function_calls / invoke / parameter

    @Test("Anthropic function_calls с invoke/parameter парсится")
    func parsesAnthropicFunctionCalls() {
        let text = """
        <function_calls>
        <invoke name="read_file">
        <parameter name="file_path">src/Main.swift</parameter>
        </invoke>
        <invoke name="grep">
        <parameter name="pattern">func main</parameter>
        </invoke>
        </function_calls>
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 2)
        #expect(calls[0].name == "read_file")
        #expect(args(calls[0], "file_path") == "src/Main.swift")
        #expect(calls[1].name == "grep")
        #expect(args(calls[1], "pattern") == "func main")
    }

    @Test("Одиночный invoke без обёртки function_calls парсится")
    func parsesBareInvoke() {
        let text = """
        <invoke name="list_dir">
        <parameter name="path">.</parameter>
        </invoke>
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "list_dir")
        #expect(args(calls[0], "path") == ".")
    }

    // MARK: - Anthropic tool_use / input

    @Test("Anthropic tool_use с input-JSON парсится")
    func parsesToolUseWithJsonInput() {
        let text = """
        <tool_use id="call_1" name="edit_file">
        <input>{"file_path": "src/Main.swift", "old_string": "a", "new_string": "b"}</input>
        </tool_use>
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "edit_file")
        #expect(args(calls[0], "file_path") == "src/Main.swift")
        #expect(args(calls[0], "old_string") == "a")
        #expect(args(calls[0], "new_string") == "b")
    }

    @Test("Anthropic tool_use с input k=v парсится")
    func parsesToolUseWithKVInput() {
        let text = """
        <tool_use name="run_command">
        <input>command="ls -la"</input>
        </tool_use>
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "run_command")
        #expect(args(calls[0], "command") == "ls -la")
    }

    // MARK: - <function_call name=... arguments="{json}">

    @Test("function_call с arguments как JSON-строкой парсится")
    func parsesFunctionCallTagWithJsonArguments() {
        let text = """
        <function_call name="write_file" arguments='{"file_path": "a.txt", "content": "hi"}'></function_call>
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "write_file")
        #expect(args(calls[0], "file_path") == "a.txt")
        #expect(args(calls[0], "content") == "hi")
    }

    @Test("function_call с вложенными param-тегами парсится")
    func parsesFunctionCallTagWithParamChildren() {
        let text = """
        <function_call name="glob">
        <param name="pattern">**/*.swift</param>
        </function_call>
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "glob")
        #expect(args(calls[0], "pattern") == "**/*.swift")
    }

    // MARK: - JSON-аргументы строкой (Llama/OpenAI verbose) — центральный путь

    @Test("arguments как JSON-строка в ```tool блоке парсится")
    func parsesStringArgumentsInsideToolFence() {
        let text = """
        ```tool
        {"name": "grep", "arguments": "{\\"pattern\\": \\"needle\\", \\"path\\": \\"src\\"}"}
        ```
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "grep")
        #expect(args(calls[0], "pattern") == "needle")
        #expect(args(calls[0], "path") == "src")
    }

    @Test("tool_calls-контейнер с function/arguments-строкой парсится")
    func parsesToolCallsContainerWithStringArguments() {
        let text = """
        {"tool_calls": [{"type": "function", "function": {"name": "list_dir", "arguments": "{\\"path\\": \\".\\"}"}}]}
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls[0].name == "list_dir")
        #expect(args(calls[0], "path") == ".")
    }

    // MARK: - Mistral [TOOL_CALLS] и Hermes <|python_tag|>

    @Test("Mistral [TOOL_CALLS] с массивом вызовов")
    func parsesMistralToolCallsMarker() {
        let text = #"[TOOL_CALLS][{"name": "list_dir", "arguments": {"path": "."}}, {"name": "read_file", "arguments": {"path": "a.md", "limit": 5}}]"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 2)
        #expect(calls[0].name == "list_dir")
        #expect(args(calls[1], "path") == "a.md")
        #expect(args(calls[1], "limit") == "5")
    }

    @Test("Hermes <|python_tag|> одиночный объект")
    func parsesPythonTagCall() {
        let text = #"<|python_tag|>{"name": "grep", "arguments": {"pattern": "pocs_page"}}"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "grep")
        #expect(args(calls[0], "pattern") == "pocs_page")
    }

    // MARK: - DeepSeek спецтокены

    @Test("DeepSeek tool▁call▁begin с fenced JSON")
    func parsesDeepSeekSpecialTokens() {
        let text = """
        <｜tool▁call▁begin｜>function<｜tool▁sep｜>list_dir
        ```json
        {"path": "auditdeck/src"}
        ```
        <｜tool▁call▁end｜>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "list_dir")
        #expect(args(calls[0], "path") == "auditdeck/src")
    }

    // MARK: - Атрибутная форма <tool_call name="…">

    @Test("<tool_call name> с JSON-телом")
    func parsesAttributeToolCall() {
        let text = #"<tool_call name="read_file">{"path": "docs/a.md", "offset": 10}</tool_call>"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "read_file")
        #expect(args(calls[0], "path") == "docs/a.md")
        #expect(args(calls[0], "offset") == "10")
    }

    // MARK: - Gemma

    @Test("Gemma start_function_call: строка, число и bool")
    func parsesGemmaFunctionCall() {
        let text = #"<start_function_call>call:read_file{path:<|"|>docs/a, b.md<|"|>,limit:42,flag:true}<end_function_call>"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "read_file")
        #expect(args(calls[0], "path") == "docs/a, b.md")
        #expect(args(calls[0], "limit") == "42")
        #expect(args(calls[0], "flag") == "true")
    }

    // MARK: - Anthropic antml-префиксы

    @Test("antml:invoke с antml:parameter")
    func parsesAntmlInvoke() {
        let text = """
        <antml:function_calls><antml:invoke name="grep"><antml:parameter name="pattern">pocs_page</antml:parameter></antml:invoke></antml:function_calls>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "grep")
        #expect(args(calls[0], "pattern") == "pocs_page")
    }

    // MARK: - Аудит 2026-12-08: устойчивость парсеров к битому входу

    @Test("Gemma: битый массив [}] не зацикливается")
    func gemmaMalformedArrayTerminates() {
        let text = #"<start_function_call>call:read_file{items:[}]}<end_function_call>"#
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.first?.name == "read_file")
    }

    @Test("Gemma: глубокая вложенность не роняет стек")
    func gemmaDeepNestingTerminates() {
        let depth = 200
        let text = "<start_function_call>call:read_file{a:" + String(repeating: "[", count: depth)
            + String(repeating: "]", count: depth) + "}<end_function_call>"
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.first?.name == "read_file")
    }

    @Test("GLM: содержимое write_file сохраняет отступы строк")
    func glmContentKeepsIndentation() {
        let text = """
        <tool_call>
        <function=write_file>
        <parameter=path>
        docs/out.md
        </parameter>
        <parameter=content>
            let x = 1
            let y = 2
        </parameter>
        </function>
        </tool_call>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(args(calls[0], "content")?.contains("    let x = 1") == true)
    }

    @Test("Marker-вызовы идут в порядке документа, а не по типу маркера")
    func markerCallsKeepDocumentOrder() {
        let text = #"<|python_tag|>{"name": "list_dir", "arguments": {"path": "."}} затем [TOOL_CALLS][{"name": "grep", "arguments": {"pattern": "x"}}]"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.map(\.name) == ["list_dir", "grep"])
    }

    @Test("Marker-массив с не-словарным элементом не теряет остальные")
    func markerArraySkipsNonDictionaries() {
        let text = #"[TOOL_CALLS][{"name": "list_dir", "arguments": {"path": "."}}, 42, {"name": "grep", "arguments": {"pattern": "x"}}]"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.map(\.name) == ["list_dir", "grep"])
    }

    @Test("DeepSeek: вызов без аргументов не наследует JSON следующего")
    func deepSeekCallWithoutArgsIsSkipped() {
        let text = """
        <｜tool▁call▁begin｜>function<｜tool▁sep｜>list_dir
        <｜tool▁call▁begin｜>function<｜tool▁sep｜>read_file
        ```json
        {"path": "a.md"}
        ```
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.map(\.name) == ["read_file"])
    }

    @Test("Атрибутная форма в верхнем регистре тоже парсится")
    func attributeUppercaseTag() {
        let text = #"<TOOL_CALL name="list_dir">{"path": "."}</TOOL_CALL>"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "list_dir")
    }

    @Test("Hermes с пробелом в <name >")
    func hermesNameWithSpace() {
        let text = #"<tool_call><name >read_file</name><args>{"path": "a.md"}</args></tool_call>"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "read_file")
        #expect(args(calls[0], "path") == "a.md")
    }

    // MARK: - Чистота: не-DSML/не-инструментные теги не трогаем

    @Test("HTML-теги и проза не дают ложных вызовов")
    func ignoresForeignMarkup() {
        let text = """
        <div class="x">тело</div>
        <invoke>без атрибута name</invoke>
        <tool_use>без name</tool_use>
        <function_call>без name</function_call>
        """
        #expect(ExtraToolCallFormatParsers.parseAll(from: text).isEmpty)
    }

    // MARK: - <tool_name>NAME</tool_name>{json} (Qwen live 2026-12-11)

    @Test("<tool_name> с JSON-аргументами парсится в живой вызов")
    func parsesToolNameJSONDialect() {
        // Дословно живой кейс: локальный qwen печатает вызов write_file текстом,
        // и файл не создавался — парсер знал только DSML/теговые диалекты.
        let text = """
        Now I'll create a clean, single Python assembler and a complete scene script, then run it.
        <tool_name>write_file</tool_name>
        {"path": "build_aquarium.py", "content": "#!/usr/bin/env python3\\ndef main():\\n    pass\\n"}
        """
        let calls = ExtraToolCallFormatParsers.parseAll(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "write_file")
        #expect(args(calls[0], "path") == "build_aquarium.py")
        #expect(args(calls[0], "content") == "#!/usr/bin/env python3\ndef main():\n    pass\n")
        // И через общий конвейер эмуляции — иначе вызов не дойдёт до исполнения.
        let piped = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(piped.first?.name == "write_file")
        #expect(args(piped[0], "path") == "build_aquarium.py")
        #expect(args(piped[0], "content") == "#!/usr/bin/env python3\ndef main():\n    pass\n")
    }

    @Test("<tool_name> с оборванным JSON не создаёт вызов")
    func toolNameTruncatedJSONYieldsNoCall() {
        // Тот же живой текст, обрезанный потоком посреди content.
        let text = """
        <tool_name>write_file</tool_name>
        {"path": "build_aquarium.py", "content": "#!/usr/bin/env python3\\nimport os\\ndef main():
        """
        #expect(ExtraToolCallFormatParsers.parseToolNameJSONCalls(from: text).isEmpty)
    }

    @Test("Манглед-скобки ⟨tool_name⟩ и нестроковые значения JSON")
    func parsesMangledToolNameDialect() {
        let text = #"⟨tool_name⟩run_command⟨/tool_name⟩ {"command": "ls -la", "timeout": 30}"#
        let calls = ExtraToolCallFormatParsers.parseToolNameJSONCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "run_command")
        #expect(args(calls[0], "command") == "ls -la")
        #expect(args(calls[0], "timeout") == "30")
    }

    @Test("Проза между </tool_name> и JSON не превращается в вызов")
    func toolNameProseBeforeJSONSkipped() {
        let text = #"<tool_name>list_dir</tool_name> вот результат: {"path": "."}"#
        #expect(ExtraToolCallFormatParsers.parseToolNameJSONCalls(from: text).isEmpty)
    }

    @Test("Неизвестный инструмент в <tool_name> пропускается")
    func toolNameUnknownToolSkipped() {
        let text = #"<tool_name>no_such_tool</tool_name> {"path": "."}"#
        #expect(ExtraToolCallFormatParsers.parseToolNameJSONCalls(from: text).isEmpty)
    }
}
