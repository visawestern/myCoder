import Dispatch
import Foundation
import Testing
@testable import MyCoderServices

/// Opt-in experiment only. It calls the pure production lexer on fictional
/// code blocks, not a renderer, shared highlight cache or live chat workflow.
/// Worker counts are concurrent child-task limits, not guaranteed CPU cores.
@Suite("Independent cold code lexer eight-worker timing", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_CODE_LEXER_WORKER_MEASURE"] == "1"))
struct CodeSyntaxWorkerTimingTests {
    private enum Kind: Equatable, Sendable {
        case text, keyword, string, comment, number, function, type, constant, decorator
        case diffAdded, diffRemoved, diffMeta

        init(_ kind: CodeTokenKind) {
            switch kind {
            case .text: self = .text
            case .keyword: self = .keyword
            case .string: self = .string
            case .comment: self = .comment
            case .number: self = .number
            case .function: self = .function
            case .type: self = .type
            case .constant: self = .constant
            case .decorator: self = .decorator
            case .diffAdded: self = .diffAdded
            case .diffRemoved: self = .diffRemoved
            case .diffMeta: self = .diffMeta
            }
        }
    }

    private struct Fact: Equatable, Sendable {
        let text: String
        let kind: Kind
    }

    private struct Input: Sendable {
        let index: Int
        let source: String
        let language: String
    }

    private struct Fixture {
        let input: Input
        let expected: [Fact]
    }

    private struct Result: Sendable {
        let index: Int
        let facts: [Fact]
        let onMainThread: Bool
    }

    private static let workerCount = 8

    @Test("Ten independent code blocks retain exactly ordered tokens with eight worker tasks")
    func measureIndependentWorkers() async throws {
        let fixtures = (0..<10).map(Self.fixture)
        let inputs = fixtures.map(\.input)
        let bytes = inputs.reduce(0) { $0 + $1.source.utf8.count }
        let expectedTokens = fixtures.reduce(0) { $0 + $1.expected.count }
        try #require(Set(inputs.map(\.source)).count == 10)

        // One untimed correctness preflight loads the lexical paths using
        // the same eight-worker topology as every recorded sample.
        try verify(await Self.runBatch(inputs), fixtures: fixtures)
        var samples: [Double] = []
        for round in 1...4 {
            let start = DispatchTime.now().uptimeNanoseconds
            let results = await Self.runBatch(inputs)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try verify(results, fixtures: fixtures)
            samples.append(elapsed)
            let mainBlocks = results.filter(\.onMainThread).count
            print("CODE_LEXER_WORKERS round=\(round) workers=\(Self.workerCount) blocks=10 " +
                  "bytes=\(bytes) tokens=\(expectedTokens) main_blocks=\(mainBlocks) ms=\(elapsed)")
        }

        try #require(samples.count == 4)
        let median = Self.median(samples)
        try #require(median > 0)
        print("CODE_LEXER_WORKERS_MEDIAN workers=\(Self.workerCount) samples=\(samples.count) " +
              "ms=\(median)")
    }

    /// - Input: immutable synthetic blocks.
    /// - Output: complete token facts in original input order.
    /// - What: partition by index; each bounded child works independently,
    ///   returning only completed value snapshots. Gathering occurs once.
    /// - Dependencies: pure tokenize and the task group, not UI or cache.
    private static func runBatch(_ inputs: [Input]) async -> [Result] {
        let workers = workerCount
        return await withTaskGroup(of: [Result].self) { group in
            for worker in 0..<workers {
                group.addTask {
                    stride(from: worker, to: inputs.count, by: workers).map { index in
                        Self.lex(inputs[index])
                    }
                }
            }
            var combined: [Result] = []
            for await partition in group {
                combined.append(contentsOf: partition)
            }
            return combined.sorted { $0.index < $1.index }
        }
    }

    /// - Input: one synthetic block.
    /// - Output: exhaustive, immutable lexical facts.
    /// - What: keep production CodeToken and its kind within this worker;
    ///   neither the non-Sendable UI types nor an unchecked conformance
    ///   cross the concurrent boundary. Record thread solely as a diagnostic.
    /// - Dependencies: CodeSyntaxHighlighter.tokenize, no attributed output.
    private static func lex(_ input: Input) -> Result {
        let onMainThread = Thread.isMainThread
        let facts = CodeSyntaxHighlighter.tokenize(input.source, language: input.language).map {
            Fact(text: $0.text, kind: Kind($0.kind))
        }
        return Result(index: input.index, facts: facts, onMainThread: onMainThread)
    }

    /// - Input: output facts and independent expected token sequences.
    /// - Output: none; throws and records a test failure on any mismatch.
    /// - What: require block order, every kind, every text fragment and
    ///   byte-for-byte original text (not just token count or string length).
    /// - Dependencies: each fixture's independent token oracle.
    private func verify(_ results: [Result], fixtures: [Fixture]) throws {
        try #require(results.map(\.index) == fixtures.map { $0.input.index })
        for (result, fixture) in zip(results, fixtures) {
            try #require(result.facts == fixture.expected)
            let reconstructed = result.facts.map(\.text).joined()
            try #require(reconstructed.utf8.elementsEqual(fixture.input.source.utf8))
        }
    }

    /// - Input: fixture index, unique comment/string marker.
    /// - Output: repeatable lexical sample with exact expected output.
    /// - What: five language patterns, ten distinct blocks of varied size.
    /// - Dependencies: literal independent expected token fragments.
    private static func fixture(_ index: Int) -> Fixture {
        let marker = "fixture-\(index) α🙂"
        let language: String
        let unit: [Fact]
        switch index % 5 {
        case 0:
            language = "swift"
            unit = [
                Fact(text: "let", kind: .keyword), Fact(text: " value = ", kind: .text),
                Fact(text: "1", kind: .number), Fact(text: " ", kind: .text),
                Fact(text: "// " + marker, kind: .comment), Fact(text: "\n", kind: .text)
            ]
        case 1:
            language = "sql"
            unit = [
                Fact(text: "SELECT", kind: .keyword), Fact(text: " ", kind: .text),
                Fact(text: "1", kind: .number), Fact(text: " ", kind: .text),
                Fact(text: "-- " + marker, kind: .comment), Fact(text: "\n", kind: .text)
            ]
        case 2:
            language = "python"
            unit = [
                Fact(text: "r\"\"\"" + marker + "\n# literal\"\"\"", kind: .string),
                Fact(text: " ", kind: .text), Fact(text: "# note", kind: .comment),
                Fact(text: "\n", kind: .text)
            ]
        case 3:
            language = "html"
            let body = "<!-- " + marker + String(repeating: " body - >", count: 8) + " -->"
            unit = [Fact(text: body, kind: .comment), Fact(text: "\n", kind: .text)]
        default:
            language = "json"
            unit = [
                Fact(text: "\"" + marker + "\"", kind: .string), Fact(text: ": ", kind: .text),
                Fact(text: "1", kind: .number), Fact(text: "\n", kind: .text)
            ]
        }

        let expected = Array(repeating: unit, count: 300 + index * 31).flatMap { $0 }
        let source = expected.map(\.text).joined()
        return Fixture(input: Input(index: index, source: source, language: language), expected: expected)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }
}
