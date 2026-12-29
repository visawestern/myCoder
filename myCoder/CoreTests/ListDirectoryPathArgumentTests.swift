import Foundation
import Testing
@testable import MyCoderCore

@Suite("Literal list_dir text path admission and semantic key")
struct ListDirectoryPathArgumentTests {
    private func fenced(_ body: String) -> String { "\u{60}\u{60}\u{60}tool\n" + body + "\n\u{60}\u{60}\u{60}" }

    @Test("Typed JSON values never silently become omitted or stringified directories", arguments: [
        #"{"path":null}"#, #"{"path":false}"#, #"{"path":7}"#, #"{"path":[]}"#, #"{"path":{}}"#,
        #"{"path":""}"#, #"{"path":"a\u0000b"}"#, #"{"path":"a","folder":"b"}"#,
    ])
    func invalidJSON(arguments: String) throws {
        let body = #"{"name":"LS","arguments":"# + arguments + "}"
        for wire in [fenced(body), body] {
            let call = try #require(WebToolProtocolEmulator.parseToolCalls(from: wire).first)
            #expect(ListDirectoryPathArguments.violation(call.arguments) != nil)
            #expect(WebToolProtocolEmulator.validate(call, projectRoot: "/synthetic", accessLevel: .fullAccess) != nil)
        }
    }

    @Test("Empty text captures stay explicit in short, verbose and informal forms", arguments: [
        #"<list_dir>path=""</list_dir>"#,
        #"<list_dir>path=''</list_dir>"#,
        #"<list_dir>path=</list_dir>"#,
        #"<tool_call>list_dir<arg_key>path</arg_key><arg_value></arg_value></tool_call>"#,
        #"[tool call: list_dir with folder=""]"#,
        #"<tool_use name="list_dir"><input>path=""</input></tool_use>"#,
        #"<invoke name="list_dir"><parameter name="path"></parameter></invoke>"#,
    ])
    func explicitEmpty(wire: String) throws {
        let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { ListDirectoryPathArguments.violation($0.arguments) != nil })
    }

    @Test("Typed JSON text dialects preserve refusal for explicit non-string path", arguments: [
        #"<|tool_call_begin|>functions.list_dir:0<|tool_call_argument_begin|>{"path":null}<|tool_call_end|>"#,
        #"<|START_ACTION|>[{"tool_name":"list_dir","parameters":{"path":false}}]<|END_ACTION|>"#,
        #"functools[{"name":"list_dir","arguments":{"path":[]}}]"#,
        #"✿FUNCTION✿: list_dir ✿ARGS✿: {"path":null}"#,
        #"<tool_call><name>list_dir</name><args>{"path":null}</args></tool_call>"#,
        #"<|DSML| invoke name="list_dir"><|DSML| parameter name="path" string="false">null</|DSML| parameter></|DSML| invoke>"#,
    ])
    func typedDialectsRefuse(wire: String) {
        let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { ListDirectoryPathArguments.violation($0.arguments) != nil })
    }

    @Test("DSML literal fullwidth character and NBSP inside a directory remain exact")
    func dsmlLiteralPreserved() throws {
        let wire = #"<｜DSML｜ invoke name="list_dir"><｜DSML｜ parameter name="path" string="true">cafe｜ไทย dir</｜DSML｜ parameter></｜DSML｜ invoke>"#
        let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
        let path = try #require(calls.first?.arguments["path"])
        #expect(Data(path.utf8) == Data("cafe｜ไทย\u{00a0}dir".utf8))
    }

    @Test("Omitted root and equivalent literal aliases normalize to one path key, without inventing a path")
    func equivalentAliases() throws {
        let target = "Cafe\u{301}\u{00a0}โฟลเดอร์ \"quoted\""
        let native = NativeToolCall(name: "LS", arguments: NativeToolCall.jsonArguments(["file_path": target]))
        let encoded = try #require(String(data: JSONEncoder().encode(target), encoding: .utf8))
        let body = #"{"name":"list_dir","args":{"folder":"# + encoded + "}}"
        for wire in [fenced(body), body] {
            let text = try #require(WebToolProtocolEmulator.parseToolCalls(from: wire).first)
            let a = WebToolProtocolEmulator.normalizedArguments(for: .listDir, from: native.emulatedArguments())
            let b = WebToolProtocolEmulator.normalizedArguments(for: .listDir, from: text.arguments)
            #expect(a.keys.sorted() == ["path"])
            #expect(b.keys.sorted() == ["path"])
            #expect(Data((a["path"] ?? "").utf8) == Data(target.utf8))
            #expect(Data((b["path"] ?? "").utf8) == Data(target.utf8))
        }
        #expect(WebToolProtocolEmulator.normalizedArguments(for: .listDir, from: [:]) ==
                WebToolProtocolEmulator.normalizedArguments(for: .listDir, from: ["directory": "."]))
        #expect(ListDirectoryPathArguments.violation(["path": "\u{00e9}", "folder": "e\u{0301}"]) != nil)
        let paths = [
            WebToolCall(name: "LS", arguments: ["folder": "e\u{0301}"]),
            WebToolCall(name: "list_dir", arguments: ["path": "e\u{0301}"]),
            WebToolCall(name: "list_dir", arguments: ["path": "\u{00e9}"]),
        ]
        let unique = WebToolProtocolEmulator.deduplicated(paths)
        #expect(unique.count == 2)
    }

    @Test("Every repeated same normalized key is refused before dictionary projection", arguments: [
        #"{"path":null,"path":"valid"}"#, #"{"path":"valid","path":null}"#,
        #"{"path":"e\u0301","path":"é"}"#, #"{"path":"same","path":"same"}"#,
        #"{"path":"a","p\u0061th":"b"}"#, #"{"path":"a","PATH":"a"}"#,
    ])
    func duplicateJSONKeys(arguments: String) {
        let body = #"{"name":"list_dir","arguments":"# + arguments + "}"
        for wire in [fenced(body), body] {
            let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
            #expect(!calls.isEmpty)
            #expect(calls.allSatisfy { ListDirectoryPathArguments.violation($0.arguments) != nil })
        }
    }

    @Test("Repeated path in supported string/typed dialects or broken quote cannot become a read", arguments: [
        #"<list_dir>path="" path="valid"</list_dir>"#,
        #"<list_dir>path="valid" path=""</list_dir>"#,
        #"<list_dir>path="unterminated</list_dir>"#,
        #"<tool_call>list_dir<arg_key>path</arg_key><arg_value></arg_value><arg_key>path</arg_key><arg_value>valid</arg_value></tool_call>"#,
        #"<tool_call><name>list_dir</name><args><arg_key>path</arg_key><arg_value>valid</arg_value><arg_key>path</arg_key><arg_value></arg_value></args></tool_call>"#,
        #"<tool_call><name>list_dir</name><args>{"path":null,"path":"valid"}</args></tool_call>"#,
        #"<|DSML| invoke name="list_dir"><|DSML| parameter name="path" string="true"></|DSML| parameter><|DSML| parameter name="path" string="true">valid</|DSML| parameter></|DSML| invoke>"#,
        #"<invoke name="list_dir"><parameter name="path">valid</parameter><parameter name="path"></parameter></invoke>"#,
        #"<function=list_dir><parameter=path></parameter><parameter=path>valid</parameter></function>"#,
        #"<tool_call><parameter=list_dir><parameter=path>valid<parameter=path></tool_call>"#,
        #"<|START_ACTION|>[{"tool_name":"list_dir","parameters":{"path":false,"path":"valid"}}]<|END_ACTION|>"#,
        #"functools[{"name":"list_dir","arguments":{"path":"valid","path":null}}]"#,
        #"[TOOL_CALLS][{"name":"list_dir","arguments":{"path":"valid","path":null}}]"#,
        #"<start_function_call>call:list_dir{path:null}<end_function_call>"#,
        #"<start_function_call>call:list_dir{path:true}<end_function_call>"#,
        #"<start_function_call>call:list_dir{path:7}<end_function_call>"#,
        #"<start_function_call>call:list_dir{path:[]}<end_function_call>"#,
        #"<start_function_call>call:list_dir{path:{}}<end_function_call>"#,
        #"<start_function_call>call:list_dir{path:<|"|>unterminated}<end_function_call>"#,
        #"<start_function_call>call:list_dir{path:<|"|>a<|"|>,path:<|"|>b<|"|>}<end_function_call>"#,
    ])
    func duplicateOrInvalidDialect(wire: String) {
        let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { ListDirectoryPathArguments.violation($0.arguments) != nil })
    }

    @Test("Literal GLM and Qwen path whitespace is data, not indentation")
    func dialectWhitespaceIsLiteral() throws {
        let expected = "  Cafe\u{301}\u{00a0} ไทย  "
        let examples = [
            "<function=list_dir><parameter=path>" + expected + "</parameter></function>",
            "<tool_call><parameter=list_dir><parameter=path>" + expected + "</parameter></tool_call>",
            "<start_function_call>call:list_dir{path:<|\"|>" + expected + "<|\"|>}<end_function_call>",
            "<list_dir>path=\"" + expected + "\"</list_dir>",
        ]
        for wire in examples {
            let call = try #require(WebToolProtocolEmulator.parseToolCalls(from: wire).first)
            #expect(ListDirectoryPathArguments.violation(call.arguments) == nil)
            #expect(Data((call.arguments["path"] ?? "").utf8) == Data(expected.utf8))
        }
        let actualJSON = "{\u{00a0}\"name\":\"list_dir\",\"args\":{\"path\":\"" + expected + "\"}}"
        let call = try #require(WebToolProtocolEmulator.parseToolCalls(from: actualJSON).first)
        #expect(Data((call.arguments["path"] ?? "").utf8) == Data(expected.utf8))
    }

    @Test("JSON scanner ignores path-looking text and does not reject other tools in a batch")
    func noCollateralRejection() throws {
        let exact = #"literal "path": "x" "path": "y""#
        let encoded = try #require(String(data: JSONEncoder().encode(exact), encoding: .utf8))
        let body = #"{"name":"list_dir","args":{"path":"# + encoded + "}}"
        let call = try #require(WebToolProtocolEmulator.parseToolCalls(from: body).first)
        #expect(Data((call.arguments["path"] ?? "").utf8) == Data(exact.utf8))
        let batch = #"<|START_ACTION|>[{"tool_name":"list_dir","parameters":{"path":null,"path":"valid"}},{"tool_name":"read_file","parameters":{"path":"separate"}}]<|END_ACTION|>"#
        let calls = ExtraToolCallFormatParsers.parseCohereActionCalls(from: batch)
        #expect(calls.count == 2)
        #expect(ListDirectoryPathArguments.violation(calls[0].arguments) != nil)
        #expect(calls[1].arguments["path"] == "separate")
    }

    @Test("Directory calls with competing or repeated argument envelopes are refused before selecting one", arguments: [
        #"{"name":"list_dir","args":{},"arguments":{"path":null}}"#,
        #"{"name":"list_dir","arguments":{"path":"valid"},"parameters":{"path":null}}"#,
        #"{"name":"list_dir","args":{"path":null},"args":{"path":"valid"}}"#,
        #"{"name":"list_dir","args":{"path":"valid"},"args":{"path":null}}"#,
        #"{"name":"list_dir","args":{},"args":{}}"#,
        #"{"name":"list_dir","a\u0072gs":{},"args":{"path":null}}"#,
    ])
    func multipleArgumentEnvelopes(body: String) {
        for wire in [fenced(body), body] {
            let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
            #expect(!calls.isEmpty)
            #expect(calls.allSatisfy { ListDirectoryPathArguments.violation($0.arguments) != nil })
        }
        let other = #"{"name":"read_file","args":{"path":"fixture"},"arguments":{"path":"other"}}"#
        #expect(WebToolProtocolEmulator.parseToolCalls(from: other).first?.arguments["path"] == "fixture")
    }

    @Test("Missing path before another key is invalid; quoted equals and whitespace are literal")
    func separatedPairBoundary() throws {
        for wire in [#"<list_dir>path= limit=5</list_dir>"#,
                     #"<tool_call><name>list_dir</name><args>path= limit=5</args></tool_call>"#,
                     #"[tool call: list_dir with path= limit=5]"#] {
            let calls = WebToolProtocolEmulator.parseToolCalls(from: wire)
            #expect(!calls.isEmpty)
            #expect(calls.allSatisfy { ListDirectoryPathArguments.violation($0.arguments) != nil })
        }
        for wire in [#"<list_dir>path= "limit=5"</list_dir>"#, #"<list_dir>path=limit=5</list_dir>"#] {
            let call = try #require(WebToolProtocolEmulator.parseToolCalls(from: wire).first)
            #expect(ListDirectoryPathArguments.violation(call.arguments) == nil)
            #expect(call.arguments["path"] == "limit=5")
        }
    }

    @Test("Other typed dialect siblings remain independent of a malformed envelope")
    func multipleEnvelopeBatchBoundary() {
        let wire = #"<|START_ACTION|>[{"tool_name":"list_dir","parameters":{},"arguments":{"path":null}},{"tool_name":"read_file","parameters":{"path":"fixture"},"arguments":{"path":"other"}}]<|END_ACTION|>"#
        let calls = ExtraToolCallFormatParsers.parseCohereActionCalls(from: wire)
        #expect(calls.count == 2)
        #expect(ListDirectoryPathArguments.violation(calls[0].arguments) != nil)
        #expect(calls[1].arguments["path"] == "fixture")
    }
}
