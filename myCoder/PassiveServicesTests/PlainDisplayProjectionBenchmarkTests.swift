import Foundation
import Testing
import MyCoderCore
import MyCoderServices

/// Opt-in CPU-only measurement. This neither mounts a window nor invokes a
/// provider. Compare the original display composition with the candidate on
/// precisely the same fully materialized fixture, excluding seeding and checks.
@Suite("Plain feed display projection benchmark", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_DISPLAY_PROJECTION"] == "1"))
struct PlainDisplayProjectionBenchmarkTests {
    @Test("Paired projection times; warm fixture; no wall-clock pass threshold", arguments: [103, 4_000])
    func compareOldAndCurrent(rowCount: Int) throws {
        let source = fixture(rowCount)
        let expected = original(source)
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        try #require(expected.count == source.count && actual.count == source.count)
        // The fixture only contains text and timestamps; verify exact data
        // rather than assuming that matching row counts mean parity.
        for (lhs, rhs) in zip(expected, actual) {
            #expect(lhs.id == rhs.id)
            #expect(lhs.role == rhs.role)
            #expect(lhs.content == rhs.content)
            #expect(lhs.timestamp == rhs.timestamp)
            #expect(lhs.parts.count == rhs.parts.count)
            #expect(lhs.isFinished == rhs.isFinished)
            if lhs.role == .assistant {
                guard case .text(let old)? = lhs.parts.first,
                      case .text(let new)? = rhs.parts.first else {
                    Issue.record("Expected the one complete text part")
                    continue
                }
                #expect(old == new)
            }
        }

        // Both modes warmed once; repeated paired samples alternate order.
        // Keep the iteration count identical within each pair. 4000 rows is
        // a synthetic stress case, not the normal ten-turn visible window.
        let iterations = rowCount == 103 ? 64 : 4
        _ = measure(source, iterations: 1, project: original)
        _ = measure(source, iterations: 1, project: MessageDisplayLogic.messagesForDisplay)

        var oldSamples: [Double] = []
        var newSamples: [Double] = []
        for sample in 0..<9 {
            let old: Sample, new: Sample
            if sample.isMultiple(of: 2) {
                old = measure(source, iterations: iterations, project: original)
                new = measure(source, iterations: iterations, project: MessageDisplayLogic.messagesForDisplay)
            } else {
                new = measure(source, iterations: iterations, project: MessageDisplayLogic.messagesForDisplay)
                old = measure(source, iterations: iterations, project: original)
            }
            #expect(old.checksum == new.checksum)
            #expect(old.checksum == iterations * (rowCount + (source.last?.id.utf8.count ?? 0)))
            oldSamples.append(old.milliseconds)
            newSamples.append(new.milliseconds)
            print("P01-09 projection rows=\(rowCount) sample=\(sample) first=\(sample.isMultiple(of: 2) ? "old" : "candidate") " +
                  "iterations=\(iterations) old_ms=\(old.milliseconds) candidate_ms=\(new.milliseconds)")
        }
        print("P01-09 projection rows=\(rowCount) paired_samples=\(oldSamples.count) " +
              "old_median_ms=\(median(oldSamples)) candidate_median_ms=\(median(newSamples)) " +
              "old_raw_ms=\(oldSamples) candidate_raw_ms=\(newSamples)")
    }

    // This is the original composition at ed6209bc, not an artificial
    // replacement adding unrelated work. All constituent functions remain
    // unchanged in the candidate.
    private func original(_ messages: [Message]) -> [Message] {
        let merged = MessageDisplayLogic.mergeConsecutiveThinkingOnly(messages)
        let folded = MessageDisplayLogic.foldThinkingIntoFollowingReply(merged)
        let consolidated = MessageDisplayLogic.consolidateReasoningByTurn(folded)
        return consolidated.filter { MessageDisplayLogic.shouldDisplay($0, in: consolidated) }
    }

    private struct Sample {
        let milliseconds: Double
        let checksum: Int
    }

    private func measure(
        _ source: [Message], iterations: Int, project: ([Message]) -> [Message]
    ) -> Sample {
        var checksum = 0
        let began = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            let rows = project(source)
            // Retain a cheap observation of each projection; full equality
            // is checked above rather than included in the measured CPU work.
            checksum += rows.count + (rows.last?.id.utf8.count ?? 0)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - began
        return Sample(milliseconds: Double(elapsed) / 1_000_000 / Double(iterations), checksum: checksum)
    }

    private func median(_ samples: [Double]) -> Double {
        samples.sorted()[samples.count / 2]
    }

    private func fixture(_ rowCount: Int) -> [Message] {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<rowCount).map { index in
            // One user row, several assistant replies per turn. Markdown
            // paragraphs and a code fence approximate real text payload sizes
            // while keeping the fixture eligible for this passive fast path.
            let user = index.isMultiple(of: 10)
            let text = user ? "Question \(index): compare the fixture fields and produce a concise table." :
                "### Answer \(index)\n\n" +
                String(repeating: "A paragraph with **formatted text**, a Unicode example (текст 👩🏽‍💻), and an ordinary link.\n\n",
                       count: 4 + index % 5) +
                "~~~swift\nlet example = \(index)\n~~~\n"
            return Message(id: "benchmark-row-\(index)", role: user ? .user : .assistant,
                           content: text, parts: user ? [] : [.text(text)], isFinished: true,
                           timestamp: epoch.addingTimeInterval(Double(index)))
        }
    }
}
