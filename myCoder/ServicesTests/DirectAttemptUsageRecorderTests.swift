import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@Suite("Physical API reports for a single saved answer")
struct DirectAttemptUsageRecorderTests {
    private let chat = "recorded-A"

    private func fixture() throws -> (Message, DirectAttemptUsageRecorder) {
        let prep = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: .now))
        let message = Message(id: "reply", role: .assistant, content: "Test", isFinished: true,
                              recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts([prep]))
        let recorder = try #require(DirectAttemptUsageRecorder(sessionID: chat, assistantID: "reply", messages: [message]))
        return (message, recorder)
    }

    @Test("HTTP failure then JSON fallback or SSE correction preserves reports through SQLite and lite loading",
          arguments: [400, 501])
    @MainActor
    func recordedFallback(_ status: Int) async throws {
        let mock = RotatingChatTransportTests()
        let host = mock.host()
        let fixture = try fixture()
        var message = fixture.0
        let recorder = fixture.1
        let report = #"{"prompt_tokens":120,"completion_tokens":1,"prompt_tokens_details":{"cached_tokens":0},"cost_usd":0.007}"#
        let body = #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],"usage":\#(report)}"#
        let success = status == 400 ? "data: \(body)\n\ndata: [DONE]\n\n" : body
        RotatingChatTransportTests.FakeProvider.register(host: host, responses: [
            (status, Data("unsupported".utf8)), (200, Data(success.utf8))
        ])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            usageRecorder: recorder, session: mock.session(),
            fallbackTransport: URLSessionDirectChatTransport(session: mock.session()))
        let tools = status == 400
            ? [ToolSchema(name: "read_file", description: "", parameters: ["type": "object"])] : nil
        let stream = try await transport.stream(TurnRequest(messages: [], model: "m", tools: tools))
        let events = try await mock.collect(stream)
        #expect(events.filter { $0 == .requestStarted }.count == 2)
        #expect(RotatingChatTransportTests.FakeProvider.count(host: host) == 2)
        recorder.commit(into: &message, sessionID: chat)
        let attempts = try #require(message.recordedLocalPreparationAttempts?.observations.first?.apiAttempts)
        #expect(attempts.map(\.outcome) == [.failed, .response])
        #expect(attempts.map(\.kind) == [.stream, status == 400 ? .stream : .completion])
        #expect(attempts[0].reports.isEmpty && attempts[1].reports.count == 1)
        #expect(attempts[1].reports.first?.cacheReadTokens == 0)
        #expect(attempts[1].reports.first?.costUSD == 0.007)
        let root = "/synthetic-api-usage"
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        try db.insertProject(id: root, name: "Example", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Usage", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let saved = bridge.saveMessageReportingFailure(message, sessionId: chat)
        try #require(saved)
        let restored = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        for page in [restored.loadMessagesFull(sessionId: chat), restored.loadMessages(sessionId: chat),
                     restored.loadPassiveOpeningTail(sessionId: chat, take: 1).messages] {
            let row = try #require(page.first)
            #expect(row.rawResponses == nil && row.recordedLocalPreparationAttempts == message.recordedLocalPreparationAttempts)
        }
    }

    @Test("Reconnect and a late missing report cannot inherit an earlier report")
    func earlyReport() throws {
        let fixture = try fixture()
        var row = fixture.0
        let recorder = fixture.1
        let box = StreamAttemptBox(recordUsageEvents: true)
        box.markResponded()
        _ = box.ingest(#"data: {"usage":{"prompt_cache_hit_tokens":19,"cost_usd":0}}"#, contextBytes: 64)
        for _ in 0..<160 {
            _ = box.ingest(#"data: {"choices":[{"delta":{"content":"a"}}]}"#, contextBytes: 64)
        }
        recorder.finishStream(startedAt: .now, box: box)
        let recovered = StreamAttemptBox(recordUsageEvents: true)
        recovered.markResponded()
        _ = recovered.ingest(#"data: {"choices":[{"delta":{"content":"done"}}]}"#, contextBytes: 64)
        _ = recovered.ingest("data: [DONE]", contextBytes: 64)
        recorder.finishStream(startedAt: .now, box: recovered)
        recorder.commit(into: &row, sessionID: chat)
        let attempts = try #require(row.recordedLocalPreparationAttempts?.observations.first?.apiAttempts)
        #expect(attempts.map(\.outcome) == [.interrupted, .response])
        #expect(attempts[0].reports.first?.cacheReadTokens == 19)
        #expect(attempts[0].reports.first?.costUSD == 0)
        #expect(attempts[0].reports.first?.promptTokens == nil)
        #expect(attempts[1].reports.isEmpty)
        #expect(attempts[0].id != attempts[1].id)
    }

    @Test("An unobserved stream keeps the ordinary parser result without collecting report indexes")
    func noObserver() {
        var ordinary = DirectChatStreamAccumulator()
        var observed = DirectChatStreamAccumulator(recordUsageEvents: true)
        let frames = [#"data: {"choices":[{"delta":{"content":"same"}}]}"#]
            + Array(repeating: #"data: {"usage":{"prompt_tokens":6,"completion_tokens":1,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#,
                    count: 12) + ["data: [DONE]"]
        for frame in frames {
            _ = ordinary.ingest(frame, contextBytes: 64)
            _ = observed.ingest(frame, contextBytes: 64)
        }
        #expect(ordinary.content == "same" && ordinary.content == observed.content)
        #expect(ordinary.usage == observed.usage && ordinary.usage?.costUSD == 0)
        #expect(ordinary.rawEvents == observed.rawEvents && ordinary.sawDone == observed.sawDone)
        #expect(ordinary.usageEventIndexes.isEmpty)
        #expect(observed.usageEventIndexes == Array(5...12))
    }

    @Test("A restored maximum safe ordinal remains unchanged without overflowing")
    func ordinalLimit() throws {
        let t = Date(timeIntervalSinceReferenceDate: 100)
        let prep = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: t))
        let boundary = RecordedAPIAttempt(ordinal: Int.max - 1, kind: .completion,
            startedAt: t, finishedAt: t, outcome: .failed, reports: [])
        let saved = try #require(RecordedLocalPreparationAttempts([prep.recording([boundary])]))
        var row = Message(id: "boundary", role: .assistant, content: "",
                          recordedLocalPreparationAttempts: saved, timestamp: t)
        let recorder = try #require(DirectAttemptUsageRecorder(sessionID: chat, assistantID: row.id, messages: [row]))
        recorder.finishCompletion(startedAt: t, responseBody: nil)
        recorder.commit(into: &row, sessionID: chat)
        #expect(row.recordedLocalPreparationAttempts == saved)
    }

    @Test("Late or ambiguous owners reject evidence, history retains recent actual dispatch ordinals")
    func owner() throws {
        let fixture = try fixture()
        var row = fixture.0
        let recorder = fixture.1
        #expect(DirectAttemptUsageRecorder(sessionID: chat, assistantID: row.id, messages: [row, row]) == nil)
        for _ in 0..<20 { recorder.finishCompletion(startedAt: .now, responseBody: nil) }
        recorder.commit(into: &row, sessionID: "B")
        #expect(row.recordedLocalPreparationAttempts == fixture.0.recordedLocalPreparationAttempts)
        var retried = row
        let retry = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry, observedAt: .now))
        retried.recordedLocalPreparationAttempts = row.recordedLocalPreparationAttempts?.appending(retry)
        recorder.commit(into: &retried, sessionID: chat)
        #expect(retried.recordedLocalPreparationAttempts?.observations.last == retry)
        recorder.commit(into: &row, sessionID: chat)
        let attempts = try #require(row.recordedLocalPreparationAttempts?.observations.first?.apiAttempts)
        #expect(attempts.map(\.ordinal) == Array(5...20))
    }
}
