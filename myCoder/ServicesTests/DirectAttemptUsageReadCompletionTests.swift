import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

/// Pure observer fixtures: no URLSession, network request or actual dispatch.
@Suite("Recorded API read completion boundaries")
struct DirectAttemptUsageReadCompletionTests {
    private let start = Date(timeIntervalSince1970: 1_704_067_200)
    private let chat = "synthetic-completion-boundary"

    @Test("The same terminal SSE frame is a completed response only after a normal read return")
    func thrownReadAfterTerminal() throws {
        let pair = try fixture()
        var message = pair.0
        let recorder = pair.1
        let completed = terminalBox()
        recorder.finishStream(startedAt: start, box: completed, readCompletedNormally: true)

        // The same retained data and terminal marker do not prove the actual
        // read completed. An exception must not become a response receipt.
        let thrown = terminalBox()
        #expect(thrown.sawDone && thrown.finishReason == "stop")
        recorder.finishStream(startedAt: start, box: thrown, readCompletedNormally: false)

        let reconnect = terminalBox()
        reconnect.requestReconnect()
        recorder.finishStream(startedAt: start, box: reconnect, readCompletedNormally: false)
        // An exception before any response arrived is a failed dispatch,
        // not an interruption of already observed response data.
        let noResponse = StreamAttemptBox(recordUsageEvents: true)
        recorder.finishStream(startedAt: start, box: noResponse, readCompletedNormally: false)
        recorder.commit(into: &message, sessionID: chat)
        let attempts = try #require(message.recordedLocalPreparationAttempts?.observations.first?.apiAttempts)
        #expect(attempts.map { $0.ordinal } == [1, 2, 3, 4])
        #expect(Set(attempts.map { $0.id }).count == 4)
        #expect(attempts.map { $0.kind } == [.stream, .stream, .stream, .stream])
        #expect(attempts.map { $0.outcome } == [.response, .interrupted, .interrupted, .failed])
        // An explicit number already read from an actual SSE frame remains
        // an observation even when the surrounding response failed.
        let report = try #require(attempts[0].reports.first)
        #expect(report.promptTokens == 6 && report.cacheReadTokens == 0 && report.costUSD == 0)
        #expect(attempts[1].reports == [report] && attempts[2].reports == [report])
        #expect(attempts[3].reports.isEmpty)
    }

    @Test("A partial plain body cannot certify a response even if some JSON fields were received")
    func incompletePlainJSON() throws {
        let pair = try fixture()
        var message = pair.0
        let recorder = pair.1
        let complete = #"{"choices":[{"message":{"content":"fixture"},"finish_reason":"stop"}],"usage":{"prompt_tokens":6,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#
        let partial = String(complete.dropLast(2))
        // A clean EOF with a valid complete JSON body is not the same as a
        // clean EOF of malformed JSON, or an exception after partial data.
        recorder.finishStream(startedAt: start, box: plainBox(complete), readCompletedNormally: true)
        recorder.finishStream(startedAt: start, box: plainBox(partial), readCompletedNormally: true)
        recorder.finishStream(startedAt: start, box: plainBox(partial), readCompletedNormally: false)
        // Even a parseable prefix cannot erase an explicitly failed read.
        recorder.finishStream(startedAt: start, box: plainBox(complete), readCompletedNormally: false)
        recorder.commit(into: &message, sessionID: chat)
        let attempts = try #require(message.recordedLocalPreparationAttempts?.observations.first?.apiAttempts)
        #expect(attempts.map { $0.ordinal } == [1, 2, 3, 4])
        #expect(attempts.map { $0.outcome } == [.response, .failed, .interrupted, .interrupted])
        #expect(attempts[0].kind == .completion)
        #expect(attempts[0].reports.first?.cacheReadTokens == 0)
        #expect(attempts[1].reports.isEmpty && attempts[2].reports.isEmpty && attempts[3].reports.isEmpty)
    }

    private func fixture() throws -> (Message, DirectAttemptUsageRecorder) {
        let preparation = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: start))
        let row = Message(id: "fixture-answer", role: .assistant, content: "Synthetic",
                          recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts([preparation]),
                          timestamp: start)
        let recorder = try #require(DirectAttemptUsageRecorder(sessionID: chat, assistantID: row.id, messages: [row]))
        return (row, recorder)
    }

    private func terminalBox() -> StreamAttemptBox {
        let box = StreamAttemptBox(recordUsageEvents: true)
        box.markResponded()
        _ = box.ingest(#"data: {"choices":[{"delta":{"content":"fixture"},"finish_reason":"stop"}],"usage":{"prompt_tokens":6,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#,
                       contextBytes: 64)
        _ = box.ingest("data: [DONE]", contextBytes: 64)
        return box
    }

    private func plainBox(_ text: String) -> StreamAttemptBox {
        let box = StreamAttemptBox(recordUsageEvents: true)
        box.markResponded()
        _ = box.ingest(text, contextBytes: 64)
        return box
    }
}
