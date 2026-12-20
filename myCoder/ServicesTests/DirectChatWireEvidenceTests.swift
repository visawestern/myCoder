import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Direct response transport evidence for the last-answer badge")
struct DirectChatWireEvidenceTests {
    private let answer = #"data: {"choices":[{"delta":{"content":"Синтетическая строка 🐾"}}]}"#
    private let previous = "Синтетическая строка 🐾"
    private let reasoning = #"data: {"choices":[{"delta":{"reasoning_content":"Only thinking"}}]}"#
    private let stop = #"data: {"choices":[{"finish_reason":"stop"}]}"#
    private let done = "data: [DONE]"

    @Test func cleanWireTerminalKeepsResponseEqualityAndGenuineTextEvidence() {
        let sealed = accumulate([answer, done]).result()
        let samePriorValue = DirectChatResult(content: sealed.content, reasoning: sealed.reasoning, usage: sealed.usage,
                                             rawEvents: sealed.rawEvents, finishReason: sealed.finishReason,
                                             toolCalls: sealed.toolCalls, continuationsUsed: sealed.continuationsUsed)
        #expect(sealed.wireEvidence == .cleanTerminal)
        #expect(samePriorValue.wireEvidence == .unverified)
        #expect(sealed == samePriorValue)
        #expect(credit(sealed, previous: "") == .cleanTerminal)
        #expect(credit(accumulate([answer, stop]).result(), previous: "") == .cleanTerminal)
    }

    @Test func mixedProviderErrorAndUndecodablePayloadDoNotEarnBadgeDespiteDoneAndRetainedText() {
        let error = #"data: {"error":{"message":"Fixture interruption"}}"#
        let secondText = #"data: {"choices":[{"delta":{"content":" + partial"}}]}"#
        for fault in [error, "data: fixture-not-json"] {
            let wire = accumulate([answer, secondText, fault, done])
            #expect(wire.sawDone)
            let result = wire.result()
            #expect(result.content == previous + " + partial")
            #expect(result.finishReason == nil)
            #expect(credit(result, previous: "") == .unverified)
        }
    }

    @Test func severalVisibleFragmentsWithoutAnyCleanTerminalDoNotEarnBadge() {
        let second = #"data: {"choices":[{"delta":{"content":" + another partial"}}]}"#
        let wire = accumulate([answer, second])
        #expect(!wire.sawDone && wire.finishReason == nil)
        #expect(wire.result().content == previous + " + another partial")
        #expect(credit(wire.result(), previous: "") == .unverified)
        #expect(credit(accumulate([answer, done]).result(), previous: "", readCompleted: false) == .unverified)
    }

    @Test func reconnectCannotCreditEarlierTextOrOnlyRepeatedSpaceButRecoversWithNewText() {
        let partial = accumulate([answer]).result()
        let onlyWhitespace = #"data: {"choices":[{"delta":{"content":" \n "}}]}"#
        let repeatedWithExtraWhitespace = #"data: {"choices":[{"delta":{"content":"Синтетическая строка 🐾  "}}]}"#
        let additional = #"data: {"choices":[{"delta":{"content":" и настоящий вывод ✅"}}]}"#
        for noContribution in [[reasoning, done], [answer, done], [reasoning, onlyWhitespace, done],
                               [repeatedWithExtraWhitespace, done]] {
            let end = accumulate(noContribution).result()
            #expect(end.wireEvidence == .cleanTerminal)
            #expect(credit(end, previous: partial.content) == .unverified)
        }
        #expect(credit(accumulate([additional, stop]).result(), previous: partial.content) == .cleanTerminal)
    }

    @Test func onlyATerminalAfterTheAnswerContributesEvidenceWhileUsageMayFollowIt() {
        let later = #"data: {"choices":[{"delta":{"content":"new text"}}]}"#
        let replacement = #"data: {"choices":[{"message":{"content":"same-size"}}]}"#
        let original = #"data: {"choices":[{"delta":{"content":"old-value"}}]}"#
        let terminalWithText = #"data: {"choices":[{"delta":{"content":"Final in the same frame"},"finish_reason":"stop"}]}"#
        let usage = #"data: {"usage":{"prompt_tokens":2,"completion_tokens":1}}"#
        let heartbeat = #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#
        for frames in [[done, later], [answer, stop, later], [original, done, replacement]] {
            let misleadingTransportTerminal = accumulate(frames)
            #expect(misleadingTransportTerminal.sawDone || misleadingTransportTerminal.finishReason != nil)
            #expect(credit(misleadingTransportTerminal.result(), previous: "") == .unverified)
        }
        let endedAfterNewText = accumulate([done, later, stop, heartbeat, usage]).result()
        #expect(endedAfterNewText.usage?.completionTokens == 1)
        #expect(credit(endedAfterNewText, previous: "") == .cleanTerminal)
        #expect(credit(accumulate([terminalWithText, usage]).result(), previous: "") == .cleanTerminal)
    }

    @Test func splitStatusLinesDoNotCountAndARealNewVisibleLineStillDoes() {
        let earlier = "Earlier visible answer"
        let pairs = [("Thinking… (", "fixture)"), ("Sent via ", "fixture"),
                     ("Waiting for ", "fixture to respond…")]
        for (status, tail) in pairs {
            let terminal = DirectChatResult(content: tail, wireEvidence: .cleanTerminal)
            let beginning = earlier + "\n" + status
            let joined = StreamContinuationLogic.stitch(existing: beginning, continuation: terminal.content)
            #expect(ToolProtocolStripping.visibleText(from: joined) == earlier)
            #expect(credit(terminal, previous: beginning) == .unverified)
        }
        let real = DirectChatResult(content: "fixture)\nNew visible answer 🐾", wireEvidence: .cleanTerminal)
        #expect(credit(real, previous: earlier + "\nThinking… (") == .cleanTerminal)
    }

    @Test func validatedFullJsonStillQualifiesButAnExplicitBodyErrorDoesNot() throws {
        let normal = #"{"choices":[{"message":{"role":"assistant","content":"Fixture result"}}]}"#
        let mixed = #"{"choices":[{"message":{"role":"assistant","content":"Fixture result"}}],"error":{"message":"Fixture error"}}"#
        let direct = try #require(DirectChatClient.parseResponse(Data(normal.utf8)))
        let fallback = try #require(accumulate([normal]).fallbackResult(contextBytes: 0))
        let failure = try #require(DirectChatClient.parseResponse(Data(mixed.utf8)))
        #expect(direct == fallback)
        #expect(direct.wireEvidence == .cleanTerminal)
        #expect(credit(fallback, previous: "") == .cleanTerminal)
        #expect(failure.content == direct.content)
        #expect(failure.wireEvidence == .unverified)
    }

    private func accumulate(_ lines: [String]) -> DirectChatStreamAccumulator {
        var wire = DirectChatStreamAccumulator()
        for line in lines { _ = wire.ingest(line) }
        return wire
    }

    private func credit(_ terminal: DirectChatResult, previous: String, readCompleted: Bool = true)
        -> DirectChatResult.WireEvidence {
        let joined = StreamContinuationLogic.stitch(existing: previous, continuation: terminal.content)
        return terminal.wireEvidence.retainingContribution(
            readCompleted: readCompleted, combined: joined, previousBytes: previous.utf8.count)
    }
}
