import Foundation
import MyCoderCore
import Testing

@Suite("Per-dispatch usage evidence")
struct RecordedAPIAttemptTests {
    private let date = Date(timeIntervalSince1970: 1_730_000_000)
    private let event = #"{"id":"private-response","choices":[],"usage":{"prompt_tokens":36,"prompt_tokens_details":{"cached_tokens":0},"cost_usd":0},"extra":"private-payload"}"#

    @Test("Zero, unknown and an error remain distinct after restoration, without provider data")
    func numericRoundTrip() throws {
        let first = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: date))
        let next = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry, observedAt: date))
        let zero = try #require(RecordedAPIAttempt.Report(event: event, eventNumber: 3))
        let missing = try #require(RecordedAPIAttempt.Report(event: #"{"usage":{"prompt_tokens":5}}"#, eventNumber: 7))
        let a = first.recording([attempt(1, outcome: .failed), attempt(2, reports: [zero, missing])])
        let observations = try #require(RecordedLocalPreparationAttempts([a, next]))
        let data = try JSONEncoder().encode(observations)
        #expect(!String(decoding: data, as: UTF8.self).contains("private-"))
        let restored = try JSONDecoder().decode(RecordedLocalPreparationAttempts.self, from: data)
        #expect(restored == observations && restored.observations[1].apiAttempts == nil)
        let attempts = try #require(restored.observations.first?.apiAttempts)
        #expect(attempts[0].outcome == .failed && attempts[0].reports.isEmpty)
        #expect(attempts[1].reports.map(\.eventNumber) == [3, 7])
        #expect(attempts[1].reports.map(\.cacheReadTokens) == [0, nil])
        #expect(attempts[1].reports.map(\.costUSD) == [0, nil])
        let msg = Message(role: .assistant, content: "", recordedLocalPreparationAttempts: restored)
        for language in AppLanguage.allCases {
            let labels = RecordedAPIAttemptLabels(message: msg, language: language)
            #expect(labels.rows.count == 2)
            #expect(labels.rows[0].title.contains("#1.1") && labels.rows[1].title.contains("#1.2"))
            #expect(labels.rows[1].reports.first?.contains("0.0 USD") == true)
            #expect(labels.rows[1].reports.last?.contains("—") == true)
        }
        let foreign = Message(role: .user, content: "", recordedLocalPreparationAttempts: restored)
        #expect(RecordedAPIAttemptLabels(message: foreign, language: .english).rows.isEmpty)
    }

    @Test("Ambiguous payloads, duplicate attempts and invalid restored reports cannot create facts")
    func invalidPayload() throws {
        let first = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: date))
        let error = #"{"error":{"message":"failed"},"usage":{"cost_usd":30}}"#
        #expect(RecordedAPIAttempt.Report(event: error, eventNumber: 1) == nil)
        #expect(RecordedAPIAttempt.Report(event: #"{"usage":{"cost_usd":1,"cost_usd":3}}"#, eventNumber: 1) == nil)
        let zero = try #require(RecordedAPIAttempt.Report(event: event, eventNumber: 1))
        let valid = attempt(1, reports: [zero])
        #expect(first.recording([valid, valid]) == first)
        #expect(first.recording([attempt(1, reports: [zero, zero])]) == first)
        #expect(first.recording((1...17).map { attempt($0) }) == first)
        let bytes = try JSONEncoder().encode(first.recording([valid]))
        let text = String(decoding: bytes, as: UTF8.self)
        for replacement in ["-1", "37", "true", #""oops""#] {
            let damaged = text.replacingOccurrences(of: #""cacheReadTokens":0"#, with: #""cacheReadTokens":"# + replacement)
            let restored = try JSONDecoder().decode(RecordedLocalPreparationAttempt.self, from: Data(damaged.utf8))
            #expect(restored == first)
        }
    }

    private func attempt(_ ordinal: Int, outcome: RecordedAPIAttempt.Outcome = .response,
                         reports: [RecordedAPIAttempt.Report] = []) -> RecordedAPIAttempt {
        .init(ordinal: ordinal, kind: .stream, startedAt: date, finishedAt: date, outcome: outcome, reports: reports)
    }
}
