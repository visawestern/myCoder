import Testing
@testable import MyCoderCore

/// A short-tag value uses quote delimiters. JSON values and verbose tag
/// bodies are literal data; no parser may guess a different file path.
@Suite("Normal tool path dialect boundaries")
struct NormalToolPathDialectTests {

    @Test("Short and informal quote delimiters are syntax")
    func syntacticQuotes() throws {
        let texts = [
            #"<list_dir>path="/synthetic/a dir"</list_dir>"#,
            #"<list_dir>path='/synthetic/a dir'</list_dir>"#,
            #"[tool call: list_dir with path="/synthetic/a dir"]"#,
            #"<tool_use name="list_dir"><input>path="/synthetic/a dir"</input></tool_use>"#
        ]
        for text in texts {
            let parsed = WebToolProtocolEmulator.parseToolCallsWithIssues(from: text)
            #expect(parsed.issues.isEmpty)
            #expect(parsed.calls == [WebToolCall(name: "list_dir", arguments: ["path": "/synthetic/a dir"])])
        }
    }

    @Test("Verbose and DSML text bodies preserve quoted literal bytes")
    func literalTaggedQuotes() throws {
        let texts = [
            #"<tool_call>list_dir<arg_key>path</arg_key><arg_value>"/synthetic/a dir"</arg_value></tool_call>"#,
            #"<|DSML| invoke name="list_dir"><|DSML| parameter name="path" string="true">"/synthetic/a dir"</|DSML| parameter></|DSML| invoke>"#,
            #"<|DSML| invoke name="list_dir"><|DSML| parameter name="path" string="true">&quot;/synthetic/a dir&quot;</|DSML| parameter></|DSML| invoke>"#,
            #"<invoke name="list_dir"><parameter name="path">"/synthetic/a dir"</parameter></invoke>"#
        ]
        for text in texts {
            let parsed = WebToolProtocolEmulator.parseToolCallsWithIssues(from: text)
            #expect(parsed.issues.isEmpty)
            #expect(parsed.calls == [WebToolCall(name: "list_dir", arguments: ["path": #""/synthetic/a dir""#])])
        }
    }

    @Test("Fenced JSON parses syntax but preserves intentionally escaped quotes")
    func JSONQuoteBytes() throws {
        let cases: [(String, String)] = [
            (#"{"name":"list_dir","args":{"path":"/synthetic/a dir"}}"#, "/synthetic/a dir"),
            (#"{"name":"list_dir","args":{"path":"\"/synthetic/a dir\""}}"#, #""/synthetic/a dir""#),
            (#"{"name":"list_dir","args":{"path":"\"quoted\""}}"#, #""quoted""#)
        ]
        for (json, expected) in cases {
            let fence = String(repeating: "\u{60}", count: 3)
            let wire = fence + "tool\n" + json + "\n" + fence
            let parsed = WebToolProtocolEmulator.parseToolCallsWithIssues(from: wire)
            #expect(parsed.issues.isEmpty)
            #expect(parsed.calls == [WebToolCall(name: "list_dir", arguments: ["path": expected])])
        }
    }
}
