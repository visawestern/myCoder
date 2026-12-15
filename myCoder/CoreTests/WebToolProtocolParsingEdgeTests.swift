import Foundation
import Testing
@testable import MyCoderCore

/// Pure parser edges in `WebToolProtocolEmulator+Parsing`: dedupe, informal
/// `[tool call: …]`, tagged XML, short tags and stream-truncated stubs.
@Suite("Web tool protocol — парсеры редких форматов")
struct WebToolProtocolParsingEdgeTests {

    @Test("duplicates are removed by name plus sorted arguments")
    func deduplicatesCalls() {
        let first = WebToolCall(name: "list_dir", arguments: ["path": ".", "limit": "5"])
        let reordered = WebToolCall(name: "list_dir", arguments: ["limit": "5", "path": "."])
        let other = WebToolCall(name: "list_dir", arguments: ["path": ".."])
        let unique = WebToolProtocolEmulator.deduplicated([first, reordered, other, first])
        #expect(unique.count == 2)
        #expect(unique[0].arguments["path"] == ".")
        #expect(unique[1].arguments["path"] == "..")
    }

    @Test("голый pretty-JSON write_file с сырыми переносами и кавычками в content восстанавливается")
    func salvageBareWriteWithRawContent() {
        let text = """
        Step 1: write the scene:
        {
          "name": "write_file",
          "args": {
            "path": "aquarium_scene.js",
            "content": "// === SCENE ===
        let s = "hi";
        (function() { return 1; })();
        "
          }
        }
        After the call.
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "write_file")
        #expect(calls.first?.arguments["path"] == "aquarium_scene.js")
        #expect(calls.first?.arguments["content"]?.contains("\"hi\"") == true)
        #expect(calls.first?.arguments["content"]?.contains("return 1") == true)
    }

    @Test("вызов внутри содержимого fenced write_file не исполняется (F-TRT-2)")
    func fencedContentNotReparsed() {
        let text = """
        ```tool
        {"name":"write_file","args":{"path":"a.txt","content":"<run_command>command=ls</run_command>"}}
        ```
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "write_file")
    }

    @Test("диалектный вызов внутри tool-fence по-прежнему исполняется (регрессия F-TRT-2)")
    func dialectInsideFenceStillExecutes() {
        let text = """
        ```tool
        <tool_call>{"name":"list_dir","arguments":{"path":"."}}</tool_call>
        ```
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "list_dir")
    }

    @Test("salvage: строка } внутри content не обрывает вызов (F-MD-1)")
    func salvageDoesNotTruncateAtContentBraceLine() {
        let text = """
        {
          "name": "write_file",
          "args": {
            "path": "a.txt",
            "content": "first
        }
        second"
          }
        }
        """
        let calls = WebToolProtocolEmulator.salvageBareWriteCalls(in: text)
        #expect(calls.count == 1)
        #expect(calls.first?.call.arguments["content"]?.contains("first") == true)
        #expect(calls.first?.call.arguments["content"]?.contains("second") == true)
        if let range = calls.first?.range {
            #expect(text[range].contains("second"))
        }
    }

    @Test("неразобранный голый JSON-вызов даёт issue и фидбэк переиздания")
    func unparseableBareJSONIssues() {
        let text = """
        Searching now:
        {"name": "grep", "args": {"pattern": "unterminated}
        """
        let parsed = WebToolProtocolEmulator.parseToolCallsWithIssues(from: text)
        #expect(parsed.calls.isEmpty)
        #expect(parsed.issues.count == 1)
        #expect(parsed.issues.first?.toolName == "grep")
        let feedback = WebToolProtocolEmulator.malformedToolBlockFeedback(from: text)
        #expect(feedback?.contains("NOT executed") == true)
        #expect(feedback?.contains("grep") == false) // имя в фидбэке не требуется, важна причина
    }

    @Test("обычный JSON с неизвестным именем не считается salvage-вызовом")
    func legitJSONUntouched() {
        let text = #"{"name": "example", "value": 42}"#
        #expect(WebToolProtocolEmulator.salvageBareWriteCalls(in: text).isEmpty)
    }

    @Test("informal tool calls accept quoted, spaced, single-quoted and bare values")
    func informalForms() {
        let args = WebToolProtocolEmulator.parseInformalArgs(
            #"path="a" limit "5" pattern='x' offset=2 bare 9"#)
        #expect(args["path"] == "a")
        #expect(args["limit"] == "5")
        #expect(args["pattern"] == "x")
        #expect(args["offset"] == "2")
        // Bare `key value` is deliberately ambiguous with paths that contain
        // spaces, so the parser must not invent an argument for it.
        #expect(args["bare"] == nil)
    }

    @Test("informal tool calls with with-prefix and full response")
    func informalCallsFromResponse() {
        let calls = WebToolProtocolEmulator.parseInformalCalls(from:
            #"Before text [tool call: list_dir with path "."] after [tool call: unknown_tool path="."]"#)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "list_dir")
        #expect(calls.first?.arguments["path"] == ".")

        let bare = WebToolProtocolEmulator.parseInformalCalls(from: "[tool call: read_file]")
        #expect(bare.count == 1)
        #expect(bare.first?.arguments.isEmpty == true)
    }

    @Test("tagged XML calls ignore unknown tools and keep multiline pairs")
    func taggedCalls() {
        let text = """
        <tool_call>
          write_file
          <arg_key>path</arg_key>
          <arg_value>Sources/A.swift</arg_value>
        </tool_call>
        <tool_call>not_a_tool<arg_key>x</arg_key><arg_value>y</arg_value></tool_call>
        """
        let calls = WebToolProtocolEmulator.parseTaggedToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "write_file")
        #expect(calls.first?.arguments["path"] == "Sources/A.swift")
    }

    @Test("short XML tags parse all quoting styles")
    func shortTaggedCalls() {
        let text = #"""
        <list_dir>path=. limit="5" pattern='*' offset=2</list_dir>
        <not_a_tool>path=.</not_a_tool>
        """#
        let calls = WebToolProtocolEmulator.parseShortTaggedCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.arguments["path"] == ".")
        #expect(calls.first?.arguments["limit"] == "5")
        #expect(calls.first?.arguments["pattern"] == "*")
        #expect(calls.first?.arguments["offset"] == "2")
    }

    @Test("mangled XML truncation is detected, complete tagged bodies are not")
    func mangledXMLTruncation() {
        let mangled = "list_dir</tool_name> ⟨path⟩ ."
        let stubs = WebToolProtocolEmulator.parseTruncatedToolCallStub(from: mangled)
        #expect(stubs.count == 1)
        #expect(stubs.first?.name == "list_dir")
        #expect(stubs.first?.arguments["__mycoder_truncated"] == "1")

        let halfWritten = "list_dir</tool_name> ⟨arg_key⟩ partially"
        #expect(WebToolProtocolEmulator.parseTruncatedToolCallStub(from: halfWritten).count == 1)

        let complete = "list_dir</tool_name>⟨pattern⟩x⟨/pattern⟩"
        #expect(WebToolProtocolEmulator.parseTruncatedToolCallStub(from: complete).isEmpty)
    }

    @Test("truncated JSON stub keeps the tool name and marks it incomplete")
    func truncatedStub() {
        let text = #"call {"name": "list_dir", "arguments": {"path": "." "#
        let stubs = WebToolProtocolEmulator.parseTruncatedToolCallStub(from: text)
        #expect(stubs.count == 1)
        #expect(stubs.first?.name == "list_dir")
        #expect(stubs.first?.arguments["__mycoder_truncated"] == "1")
        #expect(stubs.first?.arguments["path"] == ".")

        let complete = #"{"name": "list_dir", "arguments": {"path": "."}}"#
        #expect(WebToolProtocolEmulator.parseTruncatedToolCallStub(from: complete).isEmpty)
        #expect(WebToolProtocolEmulator.recoveredToolName(from: #"{"name":"write_file""#) == "write_file")
    }

    // MARK: - Hermes <name>/<args> dialect (stepfun live 2026-12-08)

    @Test("Hermes <tool_call><name><args>JSON</args> парсится, несколько вызовов подряд")
    func hermesNameArgsJSON() {
        let text = """
        <tool_call>
        <name>read_file</name>
        <args>{"path": "docs/EXPLOITS_BOOK_RU.html", "limit": 120}</args>
        </tool_call>
        <tool_call><name>list_dir</name><arguments>{"path": "."}</arguments></tool_call>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 2)
        #expect(calls.first?.name == "read_file")
        #expect(calls.first?.arguments["path"] == "docs/EXPLOITS_BOOK_RU.html")
        #expect(calls.first?.arguments["limit"] == "120")
        #expect(calls.last?.name == "list_dir")
        #expect(calls.last?.arguments["path"] == ".")
    }

    @Test("Hermes write_file проходит валидацию и готов к исполнению")
    func hermesWriteFileValidates() {
        let text = #"<tool_call><name>write_file</name><args>{"path": "docs/matrix.html", "content": "<html>ok</html>"}</args></tool_call>"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "write_file")
        let call = calls[0]
        #expect(WebToolProtocolEmulator.validate(call, projectRoot: "/tmp/project", accessLevel: .fullAccess) == nil)
    }

    // MARK: - GLM <function=...><parameter=...> dialect (stepfun live 2026-12-08)

    @Test("GLM <function=><parameter=> значения обрезаются от переводов строк pretty-print")
    func glmFunctionParameter() {
        let text = """
        <tool_call>
        <function=write_file>
        <parameter=path>
        docs/matrix.html
        </parameter>
        <parameter=content>
        <html>ok</html>
        </parameter>
        </function>
        </tool_call>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "write_file")
        #expect(calls.first?.arguments["path"] == "docs/matrix.html")
        #expect(calls.first?.arguments["content"] == "<html>ok</html>")
    }

    @Test("GLM ask_user с options-массивом не теряет аргументы")
    func glmAskUser() {
        let text = """
        <tool_call>
        <function=ask_user>
        <parameter=question>
        Какой результат отдавать первым?
        </parameter>
        <parameter=options>
        ["A. HTML-матрица", "B. Roadmap"]
        </parameter>
        </function>
        </tool_call>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.first?.name == "ask_user")
        #expect(calls.first?.arguments["question"] == "Какой результат отдавать первым?")
        #expect(calls.first?.arguments["options"]?.contains("HTML-матрица") == true)
    }

    // MARK: - Unfenced JSON with spaces (stepfun live)

    @Test("Unfenced JSON с пробелами и переводами строк парсится")
    func unfencedJSONWithSpaces() {
        let spaced = #"{ "name" : "list_dir", "args" : { "path" : "." } }"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: spaced)
        #expect(calls.first?.name == "list_dir")
        #expect(calls.first?.arguments["path"] == ".")

        let pretty = """
        {
          "name": "read_file",
          "args": {
            "path": "auditdeck/src/web.rs",
            "offset": 1300,
            "limit": 60
          }
        }
        """
        let prettyCalls = WebToolProtocolEmulator.parseToolCalls(from: pretty)
        #expect(prettyCalls.first?.name == "read_file")
        #expect(prettyCalls.first?.arguments["path"] == "auditdeck/src/web.rs")
        #expect(prettyCalls.first?.arguments["offset"] == "1300")
    }

    // MARK: - Truncated stub: не склеивать соседние вызовы

    @Test("Обрезанный fenced-блок: аргументы первого вызова не поглощают второй")
    func truncatedStubDoesNotMergeNextCall() {
        let text = #"{"name": "read_file", "args": {"path": "docs/a.md", "limit": 120, {"name": "run_command", "command": "grep -n x"#
        let stubs = WebToolProtocolEmulator.parseTruncatedToolCallStub(from: text)
        #expect(stubs.count == 2)

        let first = stubs.first { $0.name == "read_file" }
        #expect(first?.arguments["path"] == "docs/a.md")
        #expect(first?.arguments["limit"] == "120")
        #expect(first?.arguments["name"] == nil, "имя следующего вызова не должно стать аргументом")
        #expect(first?.arguments["args"] == nil, "мусорное значение { не должно становиться аргументом")
        #expect(first?.arguments["command"] == nil)

        let second = stubs.first { $0.name == "run_command" }
        #expect(second?.arguments["command"] == "grep -n x")
    }
}
