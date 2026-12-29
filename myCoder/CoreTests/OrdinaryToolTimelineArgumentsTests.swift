import Foundation
import Testing
@testable import MyCoderCore

@Suite("Ordinary native timeline arguments are exact projections")
struct OrdinaryToolTimelineArgumentsTests {
    @Test("The actual nonfile display is stable and verifies against raw JSON")
    func nativeProjection() {
        let raw = #"{"path":"snapshots","recursive":false,"limit":5}"#
        let args = NativeToolCall(name: "list_dir", arguments: raw).emulatedArguments()
        let display = OrdinaryToolTimelineArguments.display(args)
        #expect(display == "limit=5 path=snapshots recursive=false")
        #expect(OrdinaryToolTimelineArguments.matches(tool: "list_dir", raw: raw, shown: display))
        #expect(!OrdinaryToolTimelineArguments.matches(tool: "list_dir", raw: raw, shown: "path=snapshots"))
        #expect(!OrdinaryToolTimelineArguments.matches(tool: "list_dir", raw: raw, shown: "limit=5 path=other recursive=false"))
        #expect(!OrdinaryToolTimelineArguments.matches(tool: "list_dir", raw: "malformed", shown: ""))
    }

    @Test("File presentation preserves only its exact raw path; no redirect guessed")
    func filePathOnly() {
        let raw = #"{"path":"a.txt","content":"hidden body"}"#
        let exact = NativeToolCall.jsonArguments(["path": "a.txt"])
        #expect(OrdinaryToolTimelineArguments.matches(tool: "write_file", raw: raw, shown: exact))
        #expect(!OrdinaryToolTimelineArguments.matches(tool: "write_file", raw: raw, shown: NativeToolCall.jsonArguments(["path":"plan://a.txt"])))
        #expect(!OrdinaryToolTimelineArguments.matches(tool: "write_file", raw: raw, shown: "{}"))
    }
}
