import Testing
import Foundation
@testable import MyCoderCore

@MainActor
@Suite("Truncated tool-call stub recovery (audit 2026-09-08)")
struct TruncatedToolCallStubTests {
    @Test func streamCutCallIsRecoveredNotFinal() {
        // Live Qwen: the stream cut the answer mid-JSON. It is a tool call,
        // never a final answer, and the loop must ask the model to re-emit.
        let truncated = "call {\"name\": \"list_dir\", \"arguments"
        #expect(!WebToolProtocolEmulator.isFinalResponse(truncated))
        let calls = WebToolProtocolEmulator.parseToolCalls(from: truncated)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "list_dir")
        #expect(calls.first?.arguments["__mycoder_truncated"] == "1")
    }

    @Test func completeFencedCallStillParsesNormally() {
        let complete = "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: complete)
        #expect(calls.count == 1)
        #expect(calls.first?.arguments["__mycoder_truncated"] == nil)
        #expect(calls.first?.arguments["path"] == ".")
    }

    @Test func plainTextWithoutCallIsFinal() {
        #expect(WebToolProtocolEmulator.isFinalResponse("Here is the listing: a, b, c"))
    }

    @Test func unknownToolNameStaysFinal() {
        // A truncated JSON naming an unknown tool is honest garbage — do not
        // invent a tool call from it.
        let garbage = "call {\"name\": \"not_a_tool\", \"arguments"
        #expect(WebToolProtocolEmulator.isFinalResponse(garbage))
    }
}

@MainActor
@Suite("Qwen truncated XML tool-call recovery")
struct QwenTruncatedXMLTests {
    @Test func qwenLiveTruncatedResponseIsToolCall() {
        // Verbatim live response (2026-09-08): the stream cut mid-tag; this
        // is neither a final answer nor an executable call — it must parse as
        // a truncated list_dir stub so the driver asks the model to re-emit.
        let live = "<tool_name>list_dir</tool_name> \u{27E8}path\u{27E9} \u{27E8}arg_value\u{27E9} . \u{27E8}/arg_value\u{27E9}"
        #expect(!WebToolProtocolEmulator.isFinalResponse(live))
        let calls = WebToolProtocolEmulator.parseToolCalls(from: live)
        #expect(calls.contains { $0.name == "list_dir" })
    }
}

@MainActor
@Suite("Unfenced NBSP JSON tool-call recovery (Qwen live)")
struct UnfencedNBSPToolCallTests {
    @Test func qwenBrokenFenceWithNBSPStillParses() {
        // Verbatim live shape (2026-09-08): no backticks, NBSP inside JSON,
        // a stray counter line before the object.
        let live = "tool\n\n\n1\n{\"name\":\u{00A0}\"list_dir\",\u{00A0}\"args\":\u{00A0}{\"path\":\u{00A0}\".\"}}"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: live)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "list_dir")
        #expect(calls.first?.arguments["path"] == ".")
    }

    @Test func plainUnfencedJSONParses() {
        let plain = "Here you go: {\"name\": \"read_file\", \"args\": {\"path\": \"README.md\"}}"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: plain)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "read_file")
    }

    @Test func truncatedJSONStillFallsBackToStub() {
        let truncated = "call {\"name\": \"list_dir\", \"arguments"
        // No balanced object → the stub detector path stays authoritative.
        let calls = WebToolProtocolEmulator.parseToolCalls(from: truncated)
        #expect(calls.count == 1)
        #expect(calls.first?.arguments["__mycoder_truncated"] == "1")
    }
}

@MainActor
@Suite("Truncated tool_name prefix recovery (Qwen live)")
struct TruncatedToolNamePrefixTests {
    @Test func cutInsideToolNameIsRecovered() {
        // Live (2026-09-08): the stream died inside the name — "<tool_name>list".
        let live = "<tool_name>list"
        #expect(!WebToolProtocolEmulator.isFinalResponse(live))
        let calls = WebToolProtocolEmulator.parseToolCalls(from: live)
        #expect(calls.count == 1)
        #expect(calls.first?.name == "list_dir")
        #expect(calls.first?.arguments["__mycoder_truncated"] == "1")
    }

    @Test func completeToolNamePrefixIsNotMistakenForCut() {
        // "<tool_name>list_dir</tool_name>..." — the full name path above
        // handles it; the prefix detector must not fire.
        let complete = "<tool_name>grep</tool_name>⟨pattern⟩x⟨/pattern⟩⟨/tool_name⟩"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: complete)
        #expect(calls.allSatisfy { $0.arguments["__mycoder_truncated"] == nil })
    }
}
