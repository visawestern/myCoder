import Dispatch
import Foundation
import Testing
@testable import MyCoderServices

/// Diagnostic for one pure rendering step, not a complete chat or UI timing.
/// Exactly eight child tasks with bounded partitions, not a promise of eight
/// physical cores. Wall time includes dispatch/join, conversion and original-order merge.
// The fixture lives outside the Testing macro's annotated suite so its
// custom token equality is type-checked as ordinary Swift.
private enum MarkdownInlineWorkerFixture {
    private static let workerCount = 8

    // Convert each actual token within its worker. All typed associated
    // values cross isolation as immutable Sendable data; never transfer
    // renderer objects, attributed text, caches or non-Sendable tokens.
    private enum TokenReceipt: Equatable, Sendable {
        case text(String), bold(String), italic(String), code(String)
        case link(String, String)
        case mathInline(String)

        // Swift String equality is canonically equivalent; require the
        // exact UTF-8 of each payload too, including combining marks.
        static func == (lhs: TokenReceipt, rhs: TokenReceipt) -> Bool {
            switch (lhs, rhs) {
            case let (.text(a), .text(b)), let (.bold(a), .bold(b)),
                 let (.italic(a), .italic(b)), let (.code(a), .code(b)),
                 let (.mathInline(a), .mathInline(b)):
                return a.utf8.elementsEqual(b.utf8)
            case let (.link(labelA, urlA), .link(labelB, urlB)):
                return labelA.utf8.elementsEqual(labelB.utf8) && urlA.utf8.elementsEqual(urlB.utf8)
            default:
                return false
            }
        }

        init(_ token: MarkdownInlineToken) {
            switch token {
            case .text(let text): self = .text(text)
            case .bold(let text): self = .bold(text)
            case .italic(let text): self = .italic(text)
            case .code(let text): self = .code(text)
            case .link(let label, let destination): self = .link(label, destination)
            case .mathInline(let text): self = .mathInline(text)
            }
        }
    }

    private struct TurnInput: Sendable {
        let index: Int
        let runs: [String]
    }

    private struct TurnReceipt: Equatable, Sendable {
        let index: Int
        let tokens: [[TokenReceipt]]
    }

    private struct Workload {
        let label: String
        let input: [TurnInput]
        let expected: [TurnReceipt]
    }

    private static func workload(mixed: Bool) -> Workload {
        var inputs: [TurnInput] = []
        var expected: [TurnReceipt] = []
        for index in 0..<10 {
            let question = "Question \(index) about an ordinary synthetic sample α🙂"
            var runs = [question]
            var receipts: [[TokenReceipt]] = [[.text(question)]]
            for part in 0..<24 {
                let prefix = "Turn \(index) section \(part) e\u{0301} α🙂 "
                if mixed {
                    let code = "sample\(part)"
                    let titledURL = "https://example.invalid/a\(index)/\(part)"
                    let bareURL = "https://example.invalid/b\(index)/\(part)"
                    runs.append(prefix + "**strong** then _em_ then " + "\u{60}\(code)\u{60}"
                        + " and [ref](\(titledURL)) plus \(bareURL) then $x^2$ end")
                    receipts.append([
                        .text(prefix), .bold("strong"), .text(" then "), .italic("em"),
                        .text(" then "), .code(code), .text(" and "), .link("ref", titledURL),
                        .text(" plus "), .link(bareURL, bareURL), .text(" then "),
                        .mathInline("x²"), .text(" end")
                    ])
                } else {
                    let prose = prefix + String(repeating: "Ordinary display paragraph שלום 日本語  ",
                                                count: 4) + "line break\r\n  retained space "
                    runs.append(prose)
                    receipts.append([.text(prose)])
                }
            }
            inputs.append(TurnInput(index: index, runs: runs))
            expected.append(TurnReceipt(index: index, tokens: receipts))
        }
        return Workload(label: mixed ? "mixed" : "ordinary", input: inputs, expected: expected)
    }

    private static func parseTurn(_ turn: TurnInput) -> TurnReceipt {
        TurnReceipt(index: turn.index, tokens: turn.runs.map { run in
            MarkdownInlineParser.parse(run).map(TokenReceipt.init)
        })
    }

    private static func parseOrdered(_ inputs: [TurnInput]) async -> [TurnReceipt] {
        let workers = workerCount
        return await withTaskGroup(of: [TurnReceipt].self) { group in
            // Exactly eight disjoint partitions of the same fixed ten turns.
            for slot in 0..<workers {
                group.addTask {
                    var parsed: [TurnReceipt] = []
                    for position in stride(from: slot, to: inputs.count, by: workers) {
                        parsed.append(Self.parseTurn(inputs[position]))
                    }
                    return parsed
                }
            }
            var completed: [TurnReceipt] = []
            for await batch in group {
                completed.append(contentsOf: batch)
            }
            // Completion order is irrelevant to the original display order.
            return completed.sorted { $0.index < $1.index }
        }
    }

    static func runBenchmark() async throws {
        let workloads = [Self.workload(mixed: false), Self.workload(mixed: true)]
        for workload in workloads {
            let bytes = workload.input.reduce(0) { total, turn in
                total + turn.runs.reduce(0) { $0 + $1.utf8.count }
            }
            let runs = workload.input.reduce(0) { $0 + $1.runs.count }
            let tokens = workload.expected.reduce(0) { total, turn in
                total + turn.tokens.reduce(0) { $0 + $1.count }
            }
            // Independent literal oracle; only eight-worker warmup and samples.
            // There is no measured or unmeasured serial parsing baseline.
            let warm = await Self.parseOrdered(workload.input)
            try #require(warm == workload.expected)
            for round in 1...4 {
                let started = DispatchTime.now().uptimeNanoseconds
                let actual = await Self.parseOrdered(workload.input)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                try #require(actual == workload.expected)
                print("MARKDOWN_INLINE_WORKERS \(workload.label) turns=10 runs=\(runs) bytes=\(bytes) tokens=\(tokens) workers=\(workerCount) round=\(round) ms=\(elapsed)")
            }
        }
    }
}

@Suite("Markdown inline parser worker timing", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_INLINE_WORKER_MEASURE"] == "1"))
struct MarkdownInlineWorkerTimingTests {
    @Test("Eight workers preserve every inline token in original order")
    func workerTiming() async throws {
        try await MarkdownInlineWorkerFixture.runBenchmark()
    }
}
