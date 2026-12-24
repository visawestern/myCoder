import Testing
@testable import MyCoderServices

@Suite("Eight-worker passive Markdown prewarm parsing")
struct MarkdownParallelPrewarmTests {
    @Test("At most eight nonempty whole-text batches cover every index",
          arguments: [0, 1, 7, 8, 9, 17, 120])
    func rangePartition(count: Int) {
        let ranges = MarkdownMediaSegmentLogic.prewarmTextRanges(count: count)
        #expect(ranges.count == min(8, count))
        #expect(ranges.allSatisfy { !$0.isEmpty })
        #expect(ranges.flatMap { Array($0) } == Array(0..<count))
        let sizes = ranges.map(\.count)
        if let minSize = sizes.min(), let maxSize = sizes.max() {
            #expect(maxSize - minSize <= 1)
        }
    }

    @Test("Whole-text workers match exact serial prose order, duplicates, fences and images")
    func orderedProseParity() async {
        let eight = [
            "head 0\n![alt](fixture.png)\ntail 0",
            "head 1\n```swift\nlet x = 1\n```\ntail 1",
            "repeat me",
            "head 3\n```\nunfinished example",
            "ไทย 👩🏽‍💻\r\nעברית e\u{0301}",
            "repeat me",
            "  \n",
            "head 7\n![second](another.png)\n```text\nexample\n```\ntail 7"
        ]
        // No files/URL resolution: the parser only recognizes fixture syntax.
        for texts in [[], Array(eight.prefix(3)), eight, eight + eight + ["last"]] {
            let expected = MarkdownMediaSegmentLogic.proseTexts(from: texts)
            let actual = await MarkdownMediaSegmentLogic.parallelPrewarmProseTexts(from: texts)
            #expect(actual == expected)
        }
        let combined = await MarkdownMediaSegmentLogic.parallelPrewarmProseTexts(from: eight)
        #expect(combined?.filter { $0 == "repeat me" }.count == 2)
        #expect(combined?.contains("unfinished example") == false)
    }

    @Test("A parent already cancelled produces no result, even with zero input")
    func preCancelledParentReturnsNil() async {
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let nonempty = await MarkdownMediaSegmentLogic.parallelPrewarmProseTexts(from: ["synthetic"])
            let empty = await MarkdownMediaSegmentLogic.parallelPrewarmProseTexts(from: [])
            return nonempty == nil && empty == nil
        }
        let cancelled = await job.value
        #expect(cancelled)
    }

    @Test("A cancelled parsing child cannot give the caller a partial ordered seed")
    func cancelledChildDoesNotPublish() async {
        let texts = (0..<17).map { "synthetic \($0)" }
        let result = await MarkdownMediaSegmentLogic.parallelPrewarmProseTexts(from: texts) { text in
            // Deterministic cancellation in the child itself, no sleep,
            // external task, state, renderer, or scheduler change.
            if text == "synthetic 9" { withUnsafeCurrentTask { $0?.cancel() } }
            return MarkdownMediaSegmentLogic.proseTexts(from: text)
        }
        #expect(result == nil)
    }
}
