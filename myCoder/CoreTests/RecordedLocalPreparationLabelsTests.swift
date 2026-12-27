import Foundation
import Testing
import MyCoderCore

@Suite("Recorded local preparation evidence labels")
struct RecordedLocalPreparationLabelsTests {
    @Test("Unknown is not an initial attempt; only observed ordinals are shown")
    func factsDisplayWithoutReconstructing() throws {
        let second = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry,
            observedAt: Date(timeIntervalSinceReferenceDate: 3.125)))
        let fourth = try #require(RecordedLocalPreparationAttempt(ordinal: 4, kind: .busyRetry,
            observedAt: Date(timeIntervalSinceReferenceDate: 9)))
        let attempts = try #require(RecordedLocalPreparationAttempts([second, fourth]))
        let restored = try JSONDecoder().decode(RecordedLocalPreparationAttempts.self,
            from: JSONEncoder().encode(attempts))
        #expect(restored == attempts)
        #expect(RecordedLocalPreparationAttempts([fourth, second]) == nil)
        #expect(RecordedLocalPreparationAttempt(ordinal: 2, kind: .initial, observedAt: second.observedAt) == nil)
        let en = RecordedLocalPreparationLabels(attempts: restored, language: .english)
        #expect(en.details == ["Busy-session retry preparation #2 · 2001-01-01T00:00:03.125Z (UTC)",
                               "Busy-session retry preparation #4 · 2001-01-01T00:00:09Z (UTC)"])
        #expect(en.limitation == "These are observed local preparations only. Physical provider attempts, shift IDs and results are not established.")
        for language in AppLanguage.allCases {
            let unknown = RecordedLocalPreparationLabels(attempts: nil, language: language)
            let known = RecordedLocalPreparationLabels(attempts: attempts, language: language)
            #expect(unknown.details.count == 1 && known.details.count == 2)
            #expect(unknown.details != known.details && unknown.limitation == known.limitation)
            #expect(!known.heading.isEmpty && !known.limitation.isEmpty)
        }
    }
}
