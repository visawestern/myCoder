import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension OrdinaryLocalHistoryIntegrationTests {
    @Test("Actual ordinary compaction archives one accepted physical summary and reuses exact prefix only after reopen")
    func durableCompactionReopensWithRawHistoryAndOneSummary() async throws {
        let f = try Fixture(isProjectless: true)
        defer { f.cleanup() }
        let oldPairs = 65
        let summaryText = "Synthetic older tasks and confirmed outcomes retained; continue the current question."
        let summaryReply = try JSONSerialization.data(withJSONObject: ["choices": [[
            "message": ["role": "assistant", "content": summaryText], "finish_reason": "stop"]]], options: [.sortedKeys])
        let rejection = #"{"error":{"type":"invalid_request_error","param":"messages","code":"context_length_exceeded","message":"Synthetic request exceeded context"}}"#
        let (firstTurn, first) = try await f.prepare(id: "archive-first", text: "First precise new question")
        let fullFirst = try wirePrefix(first)
        try #require(fullFirst.count == oldPairs * 2 + 2)
        let (host, session, transport, fallback) = f.makeTransport(prepared: first,
            steps: [.rejected(400, rejection), .response(try sseFinal("First precise answer"))],
            archiveEnabled: true, summaryReply: summaryReply)
        defer { session.invalidateAndCancel(); Wire.remove(host) }
        let firstCompletion = try await f.run(firstTurn, prepared: first, transport: transport,
                                               agentMode: .plan, nativeTools: [])
        #expect(firstCompletion == .finalAnswer)
        let attempts = Wire.bodies(host)
        try #require(attempts.count == 2)
        #expect(try messages(attempts[0]) == fullFirst)
        let compact = try messages(attempts[1])
        #expect(attempts[1].count < attempts[0].count)
        #expect(compact.count < fullFirst.count)
        #expect(compact.first == fullFirst.first && compact.last == fullFirst.last)
        let frame = try #require(compact.dropFirst().first)
        #expect(frame["role"]?.stringValue == "assistant")
        #expect(frame["content"]?.stringValue?.contains(summaryText) == true)
        #expect(fallback.attempts.withLock { $0 } == 1)
        #expect(fallback.urls.withLock { $0 } == ["http://" + host + "/v1/chat/completions"])
        let summaryBody = try #require(fallback.bodies.withLock { $0.first })
        let summary = try #require(JSONValue.parsedIfJSON(summaryBody))
        #expect(summary["tools"] == nil && summary["stream"]?.boolValue == false)
        let saved = try f.finish(firstTurn, prepared: first, final: "First precise answer")
        let rawPairs = Array(saved.entries.prefix(oldPairs * 2)).map(\.record)
        #expect(saved.entries.count == oldPairs * 2 + 2)
        #expect(rawPairs.map(\.content) == (0..<oldPairs).flatMap { ["old-q-\($0)", "old-r-\($0)"] })
        #expect(saved.recordedTurns.last?.turn.state == .completed)

        // Reopen the actual file-backed fixture. No transient compaction session
        // or previous model invocation object is carried forward.
        session.invalidateAndCancel()
        Wire.remove(host)
        f.reopen()
        let (nextTurn, next) = try await f.prepare(id: "archive-next", text: "Second precise new question")
        #expect(try wirePrefix(next).count == oldPairs * 2 + 4)
        let (nextHost, nextSession, nextTransport, nextFallback) = f.makeTransport(prepared: next,
            steps: [.response(try sseFinal("Second precise answer"))], archiveEnabled: true, hostOverride: host)
        defer { nextSession.invalidateAndCancel(); Wire.remove(nextHost) }
        let nextCompletion = try await f.run(nextTurn, prepared: next, transport: nextTransport,
                                              agentMode: .plan, nativeTools: [])
        #expect(nextCompletion == .finalAnswer)
        let nextBodies = Wire.bodies(nextHost)
        try #require(nextBodies.count == 1)
        let reused = try messages(nextBodies[0])
        #expect(Array(reused.prefix(compact.count)) == compact)
        #expect(reused.count == compact.count + 2)
        #expect(reused.dropLast().last?["content"]?.stringValue == "First precise answer")
        #expect(reused.last?["content"]?.stringValue == "Second precise new question")
        #expect(nextFallback.attempts.withLock { $0 } == 0)
        let reopened = try f.finish(nextTurn, prepared: next, final: "Second precise answer")
        #expect(reopened.entries.count == oldPairs * 2 + 4)
        #expect(Array(reopened.entries.prefix(rawPairs.count)).map(\.record.content) == rawPairs.map(\.content))
        #expect(Array(reopened.entries.prefix(rawPairs.count)).map(\.record.id) == rawPairs.map(\.id))
        #expect(reopened.recordedTurns.map(\.turn.state) == [.completed, .completed])

        // A new physical endpoint must receive the exact full raw chronology,
        // not another provider's archive. No additional summary is required.
        let (foreignTurn, foreign) = try await f.prepare(id: "archive-foreign", text: "Third new question")
        let (otherHost, otherSession, otherTransport, otherFallback) = f.makeTransport(prepared: foreign,
            steps: [.response(try sseFinal("Third precise answer"))], archiveEnabled: true)
        defer { otherSession.invalidateAndCancel(); Wire.remove(otherHost) }
        #expect(otherHost != host)
        let foreignCompletion = try await f.run(foreignTurn, prepared: foreign, transport: otherTransport,
                                                 agentMode: .plan, nativeTools: [])
        #expect(foreignCompletion == .finalAnswer)
        let foreignBodies = Wire.bodies(otherHost)
        try #require(foreignBodies.count == 1)
        let otherActual = try messages(foreignBodies[0])
        let otherExpected = try wirePrefix(foreign)
        #expect(otherActual == otherExpected)
        #expect(otherFallback.attempts.withLock { $0 } == 0)
        let final = try f.finish(foreignTurn, prepared: foreign, final: "Third precise answer")
        #expect(final.entries.count == oldPairs * 2 + 6)
        #expect(final.recordedTurns.map(\.turn.state) == [.completed, .completed, .completed])
        #expect(f.reads.paths.withLock { $0.isEmpty })
    }

}
