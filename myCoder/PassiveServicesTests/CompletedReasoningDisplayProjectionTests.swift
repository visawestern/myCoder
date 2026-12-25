import Foundation
import Testing
import MyCoderCore
import MyCoderServices

/// Exact original composition remains the oracle for every shape. This
/// fixture contains no provider, actions, files, persistence or live UI.
@Suite("Completed single-reply reasoning display projection")
struct CompletedReasoningDisplayProjectionTests {
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("Completed visible text+reasoning single replies preserve exact existing storage and fields")
    func ordinaryReasoningTurns() throws {
        let source = makeRows(20, epoch: epoch)
        let expected = originalProjection(source)
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        try compare(actual, expected)
        #expect(actual.count == source.count)
        #expect(sameStorage(actual, source))
        let snapshot = ChatFeedRenderLogic.snapshot(from: source)
        try compare(snapshot.messages, expected)
        #expect(snapshot.pairKeys == ChatPairIndexLogic.pairKeys(for: expected))
        #expect(snapshot.lastMessageID == expected.last?.id)
    }

    @Test("Leading assistant and system rows do not turn into hidden or fabricated messages")
    func systemAndLeadingRows() throws {
        let source = [
            reply("leading", text: "Old visible answer", reasoning: "Old reasoning", at: epoch),
            Message(id: "sys", role: .system, content: "system fixture", timestamp: epoch),
            Message(id: "u", role: .user, content: "question", timestamp: epoch),
            Message(id: "sys-in-turn", role: .system, content: "another system fixture", timestamp: epoch),
            reply("a", text: "Answer", reasoning: "Thought", at: epoch)
        ]
        let expected = originalProjection(source)
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        try compare(actual, expected)
        #expect(sameStorage(actual, source))
    }

    @Test("A second assistant with reasoning still relocates actual reasoning through the original pipeline")
    func multipleRepliesRemainOriginal() throws {
        let source = [
            Message(id: "user", role: .user, content: "question", timestamp: epoch),
            reply("first", text: "Answer one", reasoning: "First reason", at: epoch),
            reply("second", text: "Answer two", reasoning: "Second reason", at: epoch)
        ]
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        let expected = originalProjection(source)
        try compare(actual, expected)
        try #require(actual.count == 3)
        #expect(actual[1].reasoning == "First reason\n\nSecond reason")
        #expect(actual[2].reasoning.isEmpty)
        #expect(!sameStorage(actual, source))
    }

    @Test("Plain then reasoning reply separated by system is still one turn and consolidates")
    func mixedRepliesWithSystemBoundary() throws {
        let source = [
            Message(id: "user", role: .user, content: "Question", timestamp: epoch),
            Message(id: "plain", role: .assistant, content: "First answer",
                    parts: [.text("First answer")], isFinished: true, timestamp: epoch),
            Message(id: "system", role: .system, content: "System fixture", timestamp: epoch),
            reply("rich", text: "Second answer", reasoning: "Later reasoning", at: epoch)
        ]
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        let expected = originalProjection(source)
        try compare(actual, expected)
        try #require(actual.count == 4)
        #expect(actual.map(\.id) == ["user", "plain", "system", "rich"])
        #expect(actual[1].reasoning == "Later reasoning")
        #expect(actual[3].reasoning.isEmpty && actual[2].role == .system)
        #expect(!sameStorage(actual, source))
    }

    @Test("Nonempty whitespace text part retains the original visible-row semantics")
    func whitespaceTextPartParity() throws {
        let source = [
            Message(id: "user", role: .user, content: "Question", timestamp: epoch),
            Message(id: "retained", role: .assistant, content: " \n",
                    parts: [.reasoning("Reason"), .text(" \t\n")], reasoning: "Reason",
                    isFinished: true, timestamp: epoch)
        ]
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        let expected = originalProjection(source)
        try compare(actual, expected)
        try #require(actual.count == 2)
        #expect(actual.last?.id == "retained")
        #expect(sameStorage(actual, source))
        guard case .text(let whitespace)? = actual.last?.parts.last else {
            Issue.record("Original whitespace text part was discarded")
            return
        }
        #expect(whitespace.utf8.elementsEqual(" \t\n".utf8))
    }

    @Test("Thinking-only, live, interrupted, blank and nonreasoning control shapes keep original behavior")
    func uncertainShapesRemainOriginal() throws {
        let user = Message(id: "user", role: .user, content: "question", timestamp: epoch)
        let answer = reply("answer", text: "Actual answer", reasoning: "Thought", at: epoch)
        let scenarios: [[Message]] = [
            [user, Message(id: "thinking", role: .assistant, content: "", parts: [.reasoning("Thinking")],
                           reasoning: "Thinking", isFinished: true, timestamp: epoch), answer],
            [user, Message(id: "streaming", role: .assistant, content: "Partial", isStreaming: true,
                           parts: [.reasoning("live")], reasoning: "live", timestamp: epoch)],
            [user, Message(id: "interrupted", role: .assistant, content: "Partial",
                           parts: [.reasoning("partial")], reasoning: "partial", isFinished: true,
                           wasInterrupted: true, timestamp: epoch)],
            [user, Message(id: "unfinished", role: .assistant, content: "Partial",
                           parts: [.reasoning("partial")], reasoning: "partial", timestamp: epoch)],
            [user, Message(id: "blank", role: .assistant, content: " \n", isFinished: true, timestamp: epoch)],
            [user, Message(id: "control", role: .assistant, content: "Answer",
                           parts: [.text("Answer"), .reasoning("Thought"), .stepStart],
                           reasoning: "Thought", isFinished: true, timestamp: epoch)]
        ]
        for source in scenarios {
            let actual = MessageDisplayLogic.messagesForDisplay(source)
            let expected = originalProjection(source)
            try compare(actual, expected)
            #expect(!sameStorage(actual, source))
        }
    }

    private func compare(_ actual: [Message], _ expected: [Message]) throws {
        try #require(actual.count == expected.count)
        for (lhs, rhs) in zip(actual, expected) {
            #expect(lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.role == rhs.role)
            #expect(lhs.content.utf8.elementsEqual(rhs.content.utf8))
            #expect(lhs.reasoning.utf8.elementsEqual(rhs.reasoning.utf8))
            #expect(lhs.reasoningSegments.map { Array($0.utf8) } == rhs.reasoningSegments.map { Array($0.utf8) })
            #expect(lhs.reasoningStartedAt == rhs.reasoningStartedAt && lhs.reasoningEndedAt == rhs.reasoningEndedAt)
            #expect(lhs.timestamp == rhs.timestamp && lhs.isFinished == rhs.isFinished && lhs.isStreaming == rhs.isStreaming)
            #expect(lhs.wasInterrupted == rhs.wasInterrupted)
            #expect(lhs.parts.map(partValue) == rhs.parts.map(partValue))
        }
    }

    private func partValue(_ part: MessagePartContent) -> [UInt8] {
        switch part {
        case .text(let text): return [0] + Array(text.utf8)
        case .reasoning(let text): return [1] + Array(text.utf8)
        case .stepStart: return [2]
        default: return [255]
        }
    }
}

private func originalProjection(_ source: [Message]) -> [Message] {
    let merged = MessageDisplayLogic.mergeConsecutiveThinkingOnly(source)
    let folded = MessageDisplayLogic.foldThinkingIntoFollowingReply(merged)
    let consolidated = MessageDisplayLogic.consolidateReasoningByTurn(folded)
    return consolidated.filter { MessageDisplayLogic.shouldDisplay($0, in: consolidated) }
}

private func sameStorage(_ lhs: [Message], _ rhs: [Message]) -> Bool {
    lhs.withUnsafeBufferPointer { left in
        rhs.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
    }
}

private func reply(_ id: String, text: String, reasoning: String, at time: Date) -> Message {
    Message(id: id, role: .assistant, content: text,
            parts: [.reasoning(reasoning), .text(text)], reasoning: reasoning,
            reasoningSegments: [reasoning], isFinished: true,
            reasoningStartedAt: time.addingTimeInterval(-2), reasoningEndedAt: time,
            timestamp: time)
}

private func makeRows(_ rowCount: Int, epoch: Date) -> [Message] {
    (0..<rowCount).map { index in
        let time = epoch.addingTimeInterval(Double(index * 6))
        if index.isMultiple(of: 2) {
            return Message(id: "user-\(index)", role: .user, content: "Question \(index)", timestamp: time)
        }
        let text = String(repeating: "Answer \(index): ordinary **prose** and a Unicode example (текст 👩🏽‍💻).\n\n", count: 7)
        let reasoning = String(repeating: "Reasoning \(index): compare the local fictional sample fields.\n", count: 8)
        return reply("assistant-\(index)", text: text, reasoning: reasoning, at: time)
    }
}

/// Paired pure-display timing, not whole-window open or first visible glyph.
/// The old full pipeline is a conservative baseline: it excludes the old
/// failed plain-row guard. No wall-clock threshold is used as a test gate.
@Suite("Completed reasoning display projection benchmark", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_DISPLAY_PROJECTION"] == "1"))
struct CompletedReasoningDisplayProjectionBenchmarkTests {
    @Test("Same immutable rich source, alternating old and current, with exact storage reuse",
          arguments: [20, 60, 250])
    func pairedProjection(rowCount: Int) throws {
        let source = makeRows(rowCount, epoch: Date(timeIntervalSince1970: 1_700_000_000))
        let expected = originalProjection(source)
        let actual = MessageDisplayLogic.messagesForDisplay(source)
        try #require(actual.count == rowCount && expected.count == rowCount)
        #expect(sameStorage(actual, source))
        for (lhs, rhs) in zip(actual, expected) {
            #expect(lhs.id.utf8.elementsEqual(rhs.id.utf8))
            #expect(lhs.content.utf8.elementsEqual(rhs.content.utf8))
            #expect(lhs.reasoning.utf8.elementsEqual(rhs.reasoning.utf8))
        }
        let iterations = 32
        _ = measure(source, iterations: 1, work: originalProjection)
        _ = measure(source, iterations: 1, work: MessageDisplayLogic.messagesForDisplay)
        var oldSamples: [Double] = [], newSamples: [Double] = []
        for i in 0..<7 {
            let old: Sample, new: Sample
            if i.isMultiple(of: 2) {
                old = measure(source, iterations: iterations, work: originalProjection)
                new = measure(source, iterations: iterations, work: MessageDisplayLogic.messagesForDisplay)
            } else {
                new = measure(source, iterations: iterations, work: MessageDisplayLogic.messagesForDisplay)
                old = measure(source, iterations: iterations, work: originalProjection)
            }
            #expect(old.checksum == new.checksum)
            oldSamples.append(old.ms)
            newSamples.append(new.ms)
        }
        print("P01 reasoning_projection rows=\(rowCount) baseline_median_ms=\(oldSamples.sorted()[3]) candidate_median_ms=\(newSamples.sorted()[3]) old_raw=\(oldSamples) new_raw=\(newSamples)")
    }

    private struct Sample {
        let ms: Double
        let checksum: Int
    }

    private func measure(_ source: [Message], iterations: Int, work: ([Message]) -> [Message]) -> Sample {
        var checksum = 0
        let begin = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations {
            let output = work(source)
            checksum += output.count + (output.last?.id.utf8.count ?? 0)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - begin
        return .init(ms: Double(elapsed) / 1_000_000 / Double(iterations), checksum: checksum)
    }
}
