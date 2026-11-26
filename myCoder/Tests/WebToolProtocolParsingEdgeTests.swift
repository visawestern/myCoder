import Foundation
import Testing
@testable import myCoder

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
}
