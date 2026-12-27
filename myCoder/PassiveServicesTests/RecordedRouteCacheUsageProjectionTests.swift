import Foundation
import Testing
import MyCoderCore

@Suite("Recorded cache evidence in selected route journal")
struct RecordedRouteCacheUsageProjectionTests {
    private let chat = "chat-é"
    private let alias = "chat-e\u{301}"
    private let firstID = "00112233-4455-6677-8899-aabbccddeeff"
    private let secondID = "fedcba98-7654-3210-fedc-ba9876543210"
    private let positive = #"{"id":"PRIVATE-RESPONSE-KEY","choices":[{"message":{"content":"PRIVATE-OUTPUT"}}],"usage":{"prompt_tokens":64,"prompt_tokens_details":{"cached_tokens":16},"cost_usd":0.125}}"#
    private let missing = #"{"usage":{"prompt_tokens":12,"prompt_tokens_details":false,"prompt_cache_hit_tokens":8}}"#
    private let zero = #"{"usage":{"prompt_tokens":3,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#
    private let ignored = #"{"error":true,"usage":{"prompt_tokens":999,"prompt_cache_hit_tokens":999}}"#

    @Test("Journal JSON roundtrip preserves exact node and event positions, never a count aggregate")
    func recordedEventsSurviveReopen() throws {
        let supplied = [
            record(id: firstID, owner: chat, events: [positive, ignored, missing, zero]),
            record(id: UUID().uuidString, owner: alias, events: [positive]),
            record(id: secondID, owner: chat, events: [zero])
        ]
        let stored = try JSONEncoder().encode(supplied)
        let restored = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: stored)
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: restored)
        #expect(rows == RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: supplied))
        #expect(rows.map(\.recordedNodeID) == [firstID, secondID])
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        #expect(first.recordedCacheEvents.map(\.eventNumber) == [1, 3, 4])
        #expect(first.recordedCacheEvents.map { $0.usage.cacheReadTokens } == [16, nil, 0])
        #expect(first.recordedCacheEvents.map { $0.usage.promptTokens } == [64, 12, 3])
        #expect(first.recordedCacheEvents.map { $0.usage.costUSD } == [0.125, nil, 0])
        #expect(last.recordedCacheEvents.map(\.eventNumber) == [1])
        #expect(last.recordedCacheEvents.first?.usage.cacheReadTokens == 0)
        #expect(first.inputTokens == 700 && first.outputTokens == 99)
        #expect(!String(describing: rows).contains("PRIVATE-"))
    }

    @Test("Ambiguous UUIDs, malformed IDs, absent owner and foreign records cannot expose observations")
    func exactUnambiguousSource() throws {
        let supplied = [
            record(id: firstID, owner: chat, events: [positive]),
            record(id: firstID.uppercased(), owner: alias, events: [zero]),
            record(id: "PRIVATE-NODE", owner: chat, events: [positive]),
            record(id: secondID, owner: chat, events: [zero]),
            record(id: UUID().uuidString, owner: nil, events: [positive]),
            record(id: UUID().uuidString, owner: alias, events: [positive])
        ]
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: supplied)
        #expect(rows.map(\.id) == [0, 2, 3])
        #expect(rows.map { $0.recordedCacheEvents.count } == [0, 0, 1])
        #expect(!String(describing: rows).contains("PRIVATE-"))
        #expect(RoutingJournalTimelinePresentation.rows(sessionID: nil, entries: supplied).isEmpty)
    }

    @Test("Malformed or absent wire data need not erase a route record or imply zero")
    func noUsableReport() throws {
        let supplied = [
            record(id: firstID, owner: chat, events: [ignored, "{malformed"]),
            record(id: secondID, owner: chat, events: nil)
        ]
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: supplied)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.recordedCacheEvents.isEmpty })
        #expect(rows.allSatisfy { $0.inputTokens == 700 })
    }

    @Test("Preview bounds preserve original event ordinals and never scan an ambiguous oversized journal")
    func boundedPreview() throws {
        let oversized = positive + String(repeating: " ", count: 16 * 1024)
        let events = [positive] + Array(repeating: "[DONE]", count: 8) + [zero, oversized, missing]
        let bounded = RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: [
            record(id: firstID, owner: chat, events: events)
        ])
        #expect(bounded.first?.recordedCacheEvents.map(\.eventNumber) == [10, 12])
        let supplied = (0..<51).map { _ in record(id: UUID().uuidString, owner: chat, events: [positive]) }
        let withheld = RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: supplied)
        #expect(withheld.count == 50 && withheld.allSatisfy { $0.recordedCacheEvents.isEmpty })
    }

    @Test("One shared preview byte budget limits heavy supplied event arrays")
    func sharedScanBudget() {
        // Each invalid frame costs a full 16 KiB probe. The newest two
        // nodes consume the 256 KiB budget; the oldest report stays unknown.
        let large = String(repeating: " ", count: 17 * 1024)
        let supplied = [
            record(id: firstID, owner: chat, events: [positive]),
            record(id: UUID().uuidString, owner: chat, events: Array(repeating: large, count: 8)),
            record(id: UUID().uuidString, owner: chat, events: Array(repeating: large, count: 8))
        ]
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: chat, entries: supplied)
        #expect(rows.count == 3 && rows.allSatisfy { $0.recordedCacheEvents.isEmpty })
    }

    @Test("Attempt remains explicitly unknown in both existing route languages")
    func explicitProvenanceLabel() {
        let key = "Recorded cache observations (bounded event preview; attempt unknown)"
        #expect(LocalizationRuntime.t(key, language: .english) == key)
        #expect(LocalizationRuntime.t(key, language: .russian)
            == "Записанные наблюдения о кэше (ограниченный просмотр событий; попытка неизвестна)")
    }

    private func record(id: String, owner: String?, events: [String]?) -> TurnRouteJournalEntry {
        .init(id: id, sessionID: owner, role: .execution,
              assignment: .init(providerID: "fixture-provider", modelID: "fixture-model"),
              startedAt: Date(timeIntervalSince1970: 100), finishedAt: Date(timeIntervalSince1970: 101),
              inputArtifacts: ["PRIVATE-ARTIFACT"], result: "PRIVATE-RESULT",
              usage: .init(inputTokens: 700, outputTokens: 99), rawResponses: events)
    }
}
