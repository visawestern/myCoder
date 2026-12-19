import Foundation
import Testing
import MyCoderCore

@Suite("Streaming progress follows the transport's native tool precedence")
struct StreamingToolProgressPrecedenceTests {
    private let now = Date(timeIntervalSince1970: 100)

    private func example(bytes: Int, closed: Bool = false) -> String {
        let body = "A Markdown example, not the actual tool call.\n```tool\n"
            + #"{"name":"append_file","args":{"path":"example.txt","content":""#
            + String(repeating: "x", count: bytes)
        return closed ? body + #""}}"# + "\n```" : body
    }

    @Test("Native file progress and cut don't duplicate a prose example")
    func onlyNativeProgressAndCut() {
        var progress = StreamingToolProgress()
        let native = NativeToolCall(id: "n0", name: "write_file",
                                    arguments: #"{"path":"sample.txt","content":""#
                                        + String(repeating: "a", count: 4_097))
        let text = example(bytes: 9_000)
        let first = progress.update(text: text, calls: [native], now: now)
        #expect(progress.cards.map(\.target) == ["sample.txt"])
        #expect(progress.cards.map(\.bytes) == [4_097])
        #expect(first == ["streaming write_file: 4.0 KB"])
        let cut = progress.update(text: text, calls: [native], cut: true, now: now.addingTimeInterval(9))
        #expect(progress.cards.map(\.target) == ["sample.txt"])
        #expect(progress.cards.allSatisfy { $0.truncatedByLimit })
        #expect(cut.count == 1)
        #expect(cut.allSatisfy { $0.hasPrefix("streaming write_file:") })
    }

    @Test("Sparse unnamed slots leave text visible until a real native call arrives")
    func provisionalTextGivesWayToNamedNativeSlot() {
        var progress = StreamingToolProgress()
        let text = example(bytes: 2)
        let early = progress.update(text: text, now: now)
        #expect(progress.cards.map(\.target) == ["example.txt"])
        #expect(early.isEmpty)
        let sparse = NativeToolCall()
        var partial = NativeToolCall(id: "n0", name: "  ", arguments: #"{"path":"sample.txt","content":"x"#)
        let beforeName = progress.update(text: text, calls: [sparse, partial], now: now.addingTimeInterval(1))
        #expect(progress.cards.map(\.target) == ["example.txt"])
        #expect(beforeName.isEmpty)

        partial.name = "write_file"
        let afterName = progress.update(text: text, calls: [sparse, partial], now: now.addingTimeInterval(2))
        #expect(progress.cards.map(\.target) == ["sample.txt"])
        #expect(progress.cards.first?.elapsed == 0)
        #expect(afterName.isEmpty)
    }

    @Test("Even a completed prose fence doesn't produce console output alongside native calls")
    func closedExampleProducesNoConsoleEntries() {
        var progress = StreamingToolProgress()
        let native = NativeToolCall(id: "n0", name: "write_file",
                                    arguments: #"{"path":"sample.txt","content":"x"}"#)
        let logs = progress.update(text: example(bytes: 9_000, closed: true), calls: [native], now: now)
        #expect(progress.cards.map(\.target) == ["sample.txt"])
        #expect(logs.isEmpty)
    }
}
