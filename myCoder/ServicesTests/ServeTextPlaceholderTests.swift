import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("The app's Serve placeholder is not provider prose")
struct ServeTextPlaceholderTests {
    @MainActor
    private final class Fixture {
        let store: MessageStore
        let phases = TurnPhaseCenter()
        let turn: TurnPhaseCenter.Turn

        init() {
            store = MessageStore(streamingWriter: StreamingMessageWriter(
                write: { _, _ in }, clock: { 100 }, schedule: { _, _ in }))
            turn = phases.begin(sessionID: "a", assistantID: "same")
            _ = phases.begin(sessionID: "b", assistantID: "same")
            store.currentSessionID = "b"
            store.feeds["a"] = .init(messages: [Message(id: "same", role: .assistant, content: "", isStreaming: true)])
            store.feeds["b"] = .init(messages: [Message(id: "same", role: .assistant, content: "other answer", isStreaming: true)])
        }

        var owning: Message? { store.feeds["a"]?.messages.first }
    }

    @Test(arguments: [false, true])
    func aProviderPrefixSurvivesItsNextDelta(initialSnapshot: Bool) {
        let f = Fixture()
        let first = "Thinking… (fixture)"
        let suffix = " is intentional prose, not a UI status."
        if initialSnapshot {
            #expect(f.store.applyServeTextSnapshot(first, reasoning: false, for: f.turn, phases: f.phases) != nil)
        } else {
            #expect(f.store.appendServeTextDelta(first, for: f.turn, phases: f.phases) != nil)
        }
        #expect(f.store.appendServeTextDelta(suffix, for: f.turn, phases: f.phases) != nil)
        #expect(f.owning?.content == first + suffix)
        #expect(f.store.messages.first?.content == "other answer")
    }

    @Test(arguments: [false, true])
    func actualAppStatusIsReplacedExactlyOnce(firstTextIsSnapshot: Bool) {
        let f = Fixture()
        let status = SendStatusText.thinkingPlaceholder(modelID: "fixture")
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        #expect(f.owning?.content == status)
        #expect(f.owning?.isServeThinkingPlaceholder == true)
        #expect(f.store.messages.first?.content == "other answer")
        #expect(f.store.applyServeTextSnapshot("reasoning can arrive first", reasoning: true,
                                              for: f.turn, phases: f.phases) != nil)
        #expect(f.owning?.isServeThinkingPlaceholder == true)

        // Real provider text can be byte-for-byte equal to the former status.
        if firstTextIsSnapshot {
            #expect(f.store.applyServeTextSnapshot(status, reasoning: false, for: f.turn, phases: f.phases) != nil)
        } else {
            #expect(f.store.appendServeTextDelta(status, for: f.turn, phases: f.phases) != nil)
        }
        #expect(f.owning?.content == status)
        #expect(f.owning?.isServeThinkingPlaceholder == false)
        #expect(f.store.appendServeTextDelta(" — as quoted in the log.", for: f.turn, phases: f.phases) != nil)
        #expect(f.owning?.content == status + " — as quoted in the log.")
        #expect(f.store.messages.first?.content == "other answer")
    }

    @Test func completionDoesNotCountTheStatusAsProviderText() {
        let f = Fixture()
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        let status = SendStatusText.thinkingPlaceholder(modelID: "fixture")
        let empty = ProviderResponseValidationLogic.serveCompletionText(message: f.owning, streamingText: "")
        #expect(empty == nil)
        #expect(ProviderResponseValidationLogic.shouldReportEmptyCompletion(
            text: empty, reasoning: nil, hasToolActivity: false))
        #expect(ProviderResponseValidationLogic.serveCompletionText(message: nil, streamingText: "") == nil)

        #expect(f.store.appendServeTextDelta(status, for: f.turn, phases: f.phases) != nil)
        let provider = ProviderResponseValidationLogic.serveCompletionText(message: f.owning, streamingText: "")
        #expect(provider == status)
        #expect(!ProviderResponseValidationLogic.shouldReportEmptyCompletion(
            text: provider, reasoning: nil, hasToolActivity: false))
        #expect(ProviderResponseValidationLogic.serveCompletionText(
            message: f.owning, streamingText: "owned stream text") == "owned stream text")
    }

    @Test(arguments: [false, true])
    func lateTextCannotConsumeStatusAfterCancelOrDisappearance(rowDisappears: Bool) {
        let f = Fixture()
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        if rowDisappears {
            f.store.feeds.removeValue(forKey: "a")
        } else {
            #expect(f.phases.move(to: .cancelled, for: f.turn))
        }

        #expect(f.store.appendServeTextDelta("late answer", for: f.turn, phases: f.phases) == nil)
        #expect(f.owning?.isServeThinkingPlaceholder == (rowDisappears ? nil : true))
        #expect(f.store.messages.first?.content == "other answer")
    }
    @Test func httpAnswerKeepsItsTextWhenSSEResumesAfterAQuestion() throws {
        let f = Fixture()
        // Same spelling as the app's status, but these bytes come from the wire.
        let providerText = SendStatusText.thinkingPlaceholder(modelID: "fixture")
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data(
            #"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"Thinking… (fixture)"}]}"#.utf8))
        #expect(f.phases.move(to: .requesting, for: f.turn))
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        let reply = try #require(f.store.applyServeHTTPResponse(
            response, streamingText: "", waitingForQuestion: true, for: f.turn, phases: f.phases))
        #expect(reply.content == providerText)
        #expect(f.owning?.isServeThinkingPlaceholder == false)
        #expect(f.owning?.isFinished == false)
        #expect(f.phases.move(to: .awaitingApproval(tool: "question"), for: f.turn))
        #expect(f.phases.move(to: .requesting, for: f.turn)) // question.replied

        let suffix = " is the quoted heading."
        #expect(f.phases.receive(.text(suffix), for: f.turn))
        #expect(f.store.appendServeTextDelta(suffix, for: f.turn, phases: f.phases) != nil)
        #expect(f.owning?.content == providerText + suffix)
        #expect(f.store.messages.first?.content == "other answer")
    }

    @Test(arguments: [false, true])
    func httpToolOnlyDoesNotCopyWaitingStatusIntoTheAnswer(waitingForQuestion: Bool) throws {
        let f = Fixture()
        let response = try JSONDecoder().decode(MimoMessageResponse.self, from: Data(
            #"{"info":{"role":"assistant"},"parts":[{"type":"tool","tool":"question","id":"q"}]}"#.utf8))
        #expect(f.phases.move(to: .requesting, for: f.turn))
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        let previousPlaceholder = try #require(f.owning?.content)
        let reply = try #require(f.store.applyServeHTTPResponse(
            response, streamingText: previousPlaceholder, waitingForQuestion: waitingForQuestion,
            for: f.turn, phases: f.phases))
        #expect(reply.content == "")
        #expect(f.owning?.content == "")
        #expect(f.owning?.isServeThinkingPlaceholder == false)
        #expect(f.owning?.isFinished == !waitingForQuestion)
        #expect(f.owning?.isStreaming == waitingForQuestion)
        #expect(reply.parts.count == 1)
        #expect(reply.parts.contains { if case .toolCall(name: "question", _, _, _) = $0 { true } else { false } })
        #expect(!ProviderResponseValidationLogic.hasVisibleContent(ProviderResponseValidationLogic.serveCompletionText(
            message: f.owning, streamingText: reply.content)))

        if waitingForQuestion {
            #expect(f.phases.move(to: .awaitingApproval(tool: "question"), for: f.turn))
            #expect(f.phases.move(to: .requesting, for: f.turn))
            #expect(f.phases.receive(.text("after question"), for: f.turn))
            #expect(f.store.appendServeTextDelta("after question", for: f.turn, phases: f.phases) != nil)
            #expect(f.owning?.content == "after question")
        }
        #expect(f.store.messages.first?.content == "other answer")
    }

    @Test func textlessHTTPPreservesAlreadyAcceptedProviderTextAndRejectsCancelledReply() throws {
        let f = Fixture()
        let status = SendStatusText.thinkingPlaceholder(modelID: "fixture")
        let toolOnly = MimoMessageResponse(parts: [.stepStart])
        #expect(f.phases.move(to: .requesting, for: f.turn))
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        #expect(f.store.appendServeTextDelta(status, for: f.turn, phases: f.phases) != nil)
        let reply = try #require(f.store.applyServeHTTPResponse(
            toolOnly, streamingText: "later buffer", waitingForQuestion: true, for: f.turn, phases: f.phases))
        #expect(reply.content == status)
        #expect(f.owning?.content == status)
        #expect(f.phases.move(to: .cancelled, for: f.turn))
        #expect(f.store.applyServeHTTPResponse(.init(parts: [.text("not ours")]), streamingText: "",
                                               waitingForQuestion: false, for: f.turn, phases: f.phases) == nil)
        #expect(f.owning?.content == status)
        #expect(f.store.messages.first?.content == "other answer")
    }

    @Test func ordinaryContentWriteClearsStatusBeforeSSEWithoutChangingReasoning() throws {
        let f = Fixture()
        let status = SendStatusText.thinkingPlaceholder(modelID: "fixture")
        #expect(f.store.setServeThinkingPlaceholder(modelID: "fixture", for: f.turn, phases: f.phases))
        // The shared tool-loop reducer publishes into Message.content before HTTP resolves.
        f.store.update(id: "same", in: "a") { row in row.reasoning = "fixture reasoning" }
        #expect(f.owning?.isServeThinkingPlaceholder == true)
        f.store.update(id: "same", in: "a") { row in row.content = status }
        #expect(f.owning?.isServeThinkingPlaceholder == false)
        #expect(f.store.appendServeTextDelta(" / still prose", for: f.turn, phases: f.phases) != nil)
        #expect(f.owning?.content == status + " / still prose")
        #expect(f.owning?.reasoning == "fixture reasoning")
        #expect(f.store.messages.first?.content == "other answer")
    }

}
