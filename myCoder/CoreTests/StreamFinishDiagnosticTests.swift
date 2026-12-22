import Foundation
import Testing
@testable import MyCoderCore

@Suite("Direct stream finish diagnostics")
struct StreamFinishDiagnosticTests {
    @Test("Known finish labels retain their meaning", arguments: [
        ("stop", "stop"), ("LENGTH", "length"), ("max_tokens", "max_tokens"),
        ("max_output_tokens", "max_output_tokens"), ("tool_calls", "tool_calls"),
        ("function_call", "function_call"), ("content_filter", "content_filter"),
        ("end_turn", "end_turn"), ("stop_sequence", "stop_sequence"), ("tool_use", "tool_use")
    ])
    func knownProviderLabels(input: String, expected: String) {
        let line = StreamSilenceLogic.endReason(done: false, finishReason: input, cancelled: false)
        #expect(line == "EOF after finish_reason=\(expected)")
    }

    @Test("An unrecognized provider label is not written to the diagnostic file", arguments: [
        "sample note from provider", String(repeating: "sample text ", count: 100)
    ])
    func unrecognizedLabelIsNotPersisted(fixture: String) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("finish-diagnostic-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("diagnostics.log")
        defer { try? FileManager.default.removeItem(at: root) }

        let ending = StreamSilenceLogic.endReason(done: false, finishReason: fixture, cancelled: false)
        let continuing = StreamFinishDiagnostic.continuationLine(
            providerValue: fixture, phase: .continuing, count: 2, bytes: 123)
        let finished = StreamFinishDiagnostic.continuationLine(
            providerValue: fixture, phase: .finished(noProgress: true), count: 2, bytes: 123)
        for line in ["[STREAM] " + ending, continuing, finished] {
            try LogFile.appendThrowing(line + "\n", to: file)
        }

        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(!saved.contains(fixture))
        #expect(saved.split(separator: "\n") == [
            "[STREAM] EOF after finish_reason=other",
            "finish=other continuation=2 bytes=123",
            "finish=other continuations=2 bytes=123 no-progress"
        ])
    }

    @Test("Trusted statuses, missing reasons and numeric progress remain readable")
    func readableFallbacks() {
        #expect(StreamSilenceLogic.endReason(done: true, finishReason: "sample", cancelled: false)
                == "EOF after [DONE]")
        #expect(StreamSilenceLogic.endReason(done: false, finishReason: "", cancelled: true)
                == "cancelled by user")
        #expect(StreamSilenceLogic.endReason(done: false, finishReason: "", cancelled: false)
                == "EOF without [DONE] (treated as interrupted stream)")
        #expect(StreamFinishDiagnostic.continuationLine(
            providerValue: nil, phase: .continuing, count: 1, bytes: 12)
                == "finish=length continuation=1 bytes=12")
        #expect(StreamFinishDiagnostic.continuationLine(
            providerValue: nil, phase: .finished(noProgress: false), count: 1, bytes: 12)
                == "finish=DONE continuations=1 bytes=12")
    }
}
