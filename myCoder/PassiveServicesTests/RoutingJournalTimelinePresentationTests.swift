import Foundation
import Testing
import MyCoderCore

@Suite("Selected-chat routing timeline metadata")
struct RoutingJournalTimelinePresentationTests {
    private let start = Date(timeIntervalSince1970: 1_704_067_200)

    @Test("Only exact selected records appear in arrival order, even with duplicate IDs")
    func exactOwner() {
        let session = "chat-é"
        let alias = "chat-e\u{301}"
        let entries = [
            record(session: session, role: .review, date: start.addingTimeInterval(10)),
            record(session: alias, role: .correction, date: start),
            record(session: nil, role: .research, date: start),
            record(session: session, role: .execution, date: start)
        ]
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: session, entries: entries)
        #expect(rows.map(\.id) == [0, 3])
        #expect(rows.map(\.role) == [.review, .execution])
        #expect(rows.map(\.startUTC) == ["2024-01-01T00:00:10Z", "2024-01-01T00:00:00Z"])
        #expect(RoutingJournalTimelinePresentation.count(sessionID: session, entries: entries) == 2)
        #expect(RoutingJournalTimelinePresentation.rows(sessionID: nil, entries: entries).isEmpty)
        #expect(RoutingJournalTimelinePresentation.count(sessionID: "", entries: entries) == 0)
    }

    @Test("Stored UTC and recorded wall interval distinguish invalid times and terminal states")
    func actualRecordedFacts() throws {
        let entries = [
            record(session: "chat", role: .execution, date: start, finish: start.addingTimeInterval(2.5)),
            record(session: "chat", role: .review, date: start, finish: start.addingTimeInterval(-2), error: "Failed"),
            record(session: "chat", role: .planning, date: start),
            record(session: "chat", role: .correction, date: Date(timeIntervalSince1970: .infinity), finish: start)
        ]
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: "chat", entries: entries)
        try #require(rows.count == 4)
        #expect(rows[0].startUTC == "2024-01-01T00:00:00Z")
        #expect(rows[0].finishUTC == "2024-01-01T00:00:02.5Z")
        #expect(rows[0].recordedIntervalSeconds == 2.5 && rows[0].outcome == .completionRecorded)
        #expect(rows[1].recordedIntervalSeconds == nil && rows[1].outcome == .errorRecorded)
        #expect(rows[1].errorReason == "Failed")
        #expect(rows[2].finishUTC == nil && rows[2].outcome == .noTerminalRecord)
        #expect(rows[3].startUTC == nil && rows[3].recordedIntervalSeconds == nil)
    }

    @Test("Stored route intervals remain distinct and round-trippable in both passive projections")
    func recordedIntervalPrecision() throws {
        // Exact binary fractions survive the stored Date's actual JSON coding.
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let intervals: [Double?] = [0, 1.0 / 8192, 1.0 / 4096, 2.5, -1.0 / 8192, nil]
        let expected: [String?] = ["0.000 s", "0.0001220703125 s", "0.000244140625 s", "2.500 s", nil, nil]
        let records = intervals.map { duration in
            record(session: "interval-chat", role: .execution, date: origin,
                   finish: duration.map { origin.addingTimeInterval($0) })
        }
        let restored = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: JSONEncoder().encode(records))
        #expect(restored == records)
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: "interval-chat", entries: restored)
        let chronology = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: "interval-chat", entries: restored)
        let projected = rows.map(\.recordedIntervalSeconds)
        let rowLabels = projected.map(RoutingJournalTimelinePresentation.recordedIntervalDisplay)
        let chronologyLabels = chronology.records.map {
            RoutingJournalTimelinePresentation.recordedIntervalDisplay($0.recordedIntervalSeconds)
        }
        let expectedIntervals: [Double?] = [0, 1.0 / 8192, 1.0 / 4096, 2.5, nil, nil]
        #expect(projected == expectedIntervals)
        #expect(rowLabels == expected)
        #expect(chronologyLabels == expected)
        for (label, scalar) in zip(rowLabels, projected) {
            if let label, let scalar {
                #expect(Double(String(label.dropLast(2))) == scalar)
            }
        }
        #expect(RoutingJournalTimelinePresentation.recordedIntervalDisplay(Double.nan) == nil)
        #expect(RoutingJournalTimelinePresentation.recordedIntervalDisplay(Double.infinity) == nil)
        #expect(RoutingJournalTimelinePresentation.recordedIntervalDisplay(-0.5) == nil)
        #expect(RoutingJournalTimelinePresentation.recordedIntervalDisplay(Double(1).nextDown) == "0.9999999999999999 s")
        let smallest = Double.leastNonzeroMagnitude
        let smallestLabel = try #require(RoutingJournalTimelinePresentation.recordedIntervalDisplay(smallest))
        #expect(Double(String(smallestLabel.dropLast(2))) == smallest)
    }

    @Test("Unknown usage stays unknown; bounded reason cannot expose raw stored payloads")
    func boundedFacts() throws {
        let secret = "sk-fictional-test-value1234"
        let entries = [
            record(session: "chat", role: .execution, date: start, error: "Rejected Bearer " + secret,
                   usage: .init(inputTokens: 0, outputTokens: nil)),
            record(session: "chat", role: .review, date: start, error: String(repeating: "payload", count: 1_000),
                   usage: .init(inputTokens: -1, outputTokens: 17))
        ]
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: "chat", entries: entries)
        try #require(rows.count == 2)
        #expect(rows[0].inputTokens == 0 && rows[0].outputTokens == nil)
        let reason = try #require(rows[0].errorReason)
        #expect(!reason.contains(secret) && reason.contains("[masked]"))
        #expect(rows[1].inputTokens == nil && rows[1].outputTokens == 17)
        #expect(rows[1].errorReason == nil && rows[1].reasonOmitted)
        #expect(rows[0].modelID == "model" && rows[0].providerID == "provider")
        #expect(!String(describing: rows).contains("RAW-PAYLOAD"))
    }

    @Test("Malformed oversized supplied journal remains bounded")
    func boundedJournal() {
        let entries = (0..<70).map { _ in record(session: "chat", role: .execution, date: start) }
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: "chat", entries: entries)
        #expect(rows.count == 50 && rows.first?.id == 20 && rows.last?.id == 69)
        #expect(RoutingJournalTimelinePresentation.count(sessionID: "chat", entries: entries) == 70)
    }

    @Test("Recorded errors and exact chat ownership survive journal coding and reselect")
    func persistedShapeRoundtrip() throws {
        let original = [
            record(session: "A", role: .execution, date: start, finish: start.addingTimeInterval(3),
                   error: "Synthetic step failed"),
            record(session: "B", role: .review, date: start.addingTimeInterval(8)),
            record(session: "A", role: .correction, date: start.addingTimeInterval(10),
                   finish: start.addingTimeInterval(12))
        ]
        let encoded = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: encoded)
        let firstA = RoutingJournalTimelinePresentation.rows(sessionID: "A", entries: original)
        let reopenedA = RoutingJournalTimelinePresentation.rows(sessionID: "A", entries: restored)
        let reopenedB = RoutingJournalTimelinePresentation.rows(sessionID: "B", entries: restored)
        #expect(restored == original && firstA == reopenedA)
        #expect(reopenedA.map(\.outcome) == [.errorRecorded, .completionRecorded])
        #expect(reopenedA.first?.errorReason == "Synthetic step failed")
        #expect(reopenedA.first?.recordedIntervalSeconds == 3)
        #expect(reopenedB.map(\.role) == [.review] && reopenedB.first?.outcome == .noTerminalRecord)
        #expect(RoutingJournalTimelinePresentation.rows(sessionID: "A", entries: restored) == reopenedA)
    }

    @Test("Recorded node IDs distinguish repeated roles after coding; duplicates remain separate")
    func recordedNodeIdentity() throws {
        let first = "00112233-4455-6677-8899-AaBbCcDdEeFf"
        let second = "fedcba98-7654-3210-fedc-ba9876543210"
        let corrupt = "sk-fictional-test-value1234"
        let invalid = [
            corrupt, "", first + " ", "Z" + String(first.dropFirst()), "é" + String(first.dropFirst(2)),
            first.replacingOccurrences(of: "-", with: "_"), String(first.dropLast()) + "\0", String(repeating: "x", count: 4097)
        ]
        let repeated = [
            record(id: first, session: "A", role: .execution, date: start, error: "Failed"),
            record(id: second, session: "A", role: .execution, date: start),
            record(id: first, session: "A", role: .execution, date: start),
            record(id: second, session: "B", role: .review, date: start)
        ]
        let original = repeated + invalid.map { id in
            record(id: id, session: "A", role: .execution, date: start)
        }
        let restored = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: JSONEncoder().encode(original))
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: "A", entries: restored)
        #expect(rows == RoutingJournalTimelinePresentation.rows(sessionID: "A", entries: original))
        #expect(rows.map(\.id) == [0, 1, 2] + Array(4..<original.count))
        #expect(rows.prefix(3).map(\.recordedNodeID) == [first, second, first])
        #expect(rows.prefix(3).allSatisfy { $0.role == .execution })
        #expect(rows.prefix(3).map(\.outcome) == [.errorRecorded, .noTerminalRecord, .noTerminalRecord])
        #expect(rows.dropFirst(3).allSatisfy { $0.recordedNodeID == nil })
        #expect(RoutingJournalTimelinePresentation.rows(sessionID: "B", entries: restored)
            .map(\.recordedNodeID) == [second])
        #expect(!String(describing: rows).contains(corrupt))
        #expect(LocalizationRuntime.t("Recorded route node ID", language: .english) == "Recorded route node ID")
        #expect(LocalizationRuntime.t("Recorded route node ID", language: .russian) == "Записанный ID узла маршрута")
    }

    @Test("Terminal route metadata is not evidence of a provider response")
    func terminalRecordWithoutResponse() throws {
        let note = TurnRouteJournalEntry(id: "route-note", sessionID: "chat", role: .execution,
            assignment: .init(providerID: "provider", modelID: "model"), startedAt: start,
            finishedAt: start, inputArtifacts: [])
        let rows = RoutingJournalTimelinePresentation.rows(sessionID: "chat", entries: [note])
        let row = try #require(rows.first)
        #expect(row.outcome == .completionRecorded)
        #expect(row.inputTokens == nil && row.outputTokens == nil)
        #expect(row.errorReason == nil && row.recordedIntervalSeconds == 0)
    }

    /// - Input: synthetic stored fields. - Output: isolated routing journal record.
    /// - What: no persistence, model call or real credentials.
    /// - Dependencies: Core value types.
    private func record(id: String = "duplicate-id", session: String?, role: ModelRole, date: Date,
                        finish: Date? = nil, error: String? = nil, usage: ModelRoleUsage? = nil) -> TurnRouteJournalEntry {
        .init(id: id, sessionID: session, role: role,
              assignment: .init(providerID: "provider", modelID: "model"), startedAt: date, finishedAt: finish,
              inputArtifacts: ["RAW-PAYLOAD"], result: "RAW-PAYLOAD", usage: usage,
              rawResponses: ["RAW-PAYLOAD"], error: error)
    }
}
