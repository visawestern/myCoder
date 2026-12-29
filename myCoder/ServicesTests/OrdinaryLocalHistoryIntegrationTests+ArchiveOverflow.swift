import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension OrdinaryLocalHistoryIntegrationTests {
    private typealias Policy = OrdinaryEstimatedCompactionFallback

    /// Pick a genuine capacity boundary using the production estimator, not a
    /// fabricated known-token receipt or a copied estimate from another body.
    private func archiveGrowthCapacity(raw: Data, archived: Data,
                                       binding: PreparedOrdinaryDirectHistory) throws -> Policy.Capacity {
        let owner = Policy.Owner(chatID: Data(binding.binding.owner.sessionID.utf8),
            turnID: binding.binding.turn.ordinaryWireAttemptID, requestID: UUID(), attemptID: UUID(),
            routeEpochID: UUID(), providerID: Data("oag09-synthetic".utf8), modelID: Data("oag09-fixture-model".utf8))
        func near(_ body: Data, _ cap: Int) throws -> Bool {
            let evidence = OrdinaryDirectCompactionBudget.evidence(owner: owner, body: body,
                capacity: .providerAdvertised(tokens: cap))
            guard case .conservativeEstimate(let estimate) = evidence,
                  case .encodedMaximum(let reserve) = estimate.outputReserve else { throw OrdinaryCompactionInterrupted() }
            return estimate.estimatedPromptTokens + reserve + estimate.safetyMarginTokens >= cap - cap / 10
        }
        var low = 1
        var high = 1_000_000
        while low < high {
            let middle = low + (high - low) / 2
            if try near(archived, middle) { low = middle + 1 }
            else { high = middle }
        }
        let archivedNear = try near(archived, low)
        let rawNear = try near(raw, low)
        try #require(!archivedNear && rawNear)
        return .providerAdvertised(tokens: low)
    }

    private func growthSummary(_ text: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [[
            "message": ["role": "assistant", "content": text], "finish_reason": "stop"]]], options: [.sortedKeys])
    }

    private struct ArchiveRow {
        let state: String
        let source: OrdinaryCompactionArchiveEvidence.Source
        let response: OrdinaryCompactionArchivedResponse?
    }

    /// Read-only independent SQLite oracle for this private fixture. It is
    /// never used as authority for any physical send or in the product route.
    private func archiveRows(_ fixture: Fixture) throws -> [ArchiveRow] {
        let reader = try Connection(fixture.sqlite.path, readonly: true)
        return try SQLiteSafeQuery.rows(reader.prepare("""
            SELECT state,source_payload,accepted_response FROM ordinary_compaction_archive
            WHERE session_id=? COLLATE BINARY ORDER BY user_rowid,rowid
            """, fixture.owner.sessionID)).map { row in
            let state = try #require(row[0] as? String)
            let source = try #require(row[1] as? Blob)
            let response: OrdinaryCompactionArchivedResponse?
            if let value = row[2] as? Blob {
                response = try JSONDecoder().decode(OrdinaryCompactionArchivedResponse.self, from: Data(value.bytes))
            } else { response = nil }
            return .init(state: state,
                source: try JSONDecoder().decode(OrdinaryCompactionArchiveEvidence.Source.self, from: Data(source.bytes)),
                response: response)
        }
    }

    @Test("A reopened accepted archive rejected by real HTTP400 grows only from known independent raw preflight",
          arguments: [true, false])
    func knownOrUnknownArchivedOverflow(knownCapacity: Bool) async throws {
        let f = try Fixture(isProjectless: true, seedPairs: 2, seedReplyRepeat: 150)
        defer { f.cleanup() }
        let rejection = #"{"error":{"type":"invalid_request_error","param":"messages","code":"context_length_exceeded","message":"Synthetic context rejection"}}"#
        let pastText = "First archived interval confirmed."
        let firstAnswer = "First new ordinary answer"
        let (firstTurn, first) = try await f.prepare(id: "growth-past", text: "First current request")
        let (host, session, transport, fallback) = f.makeTransport(prepared: first,
            steps: [.rejected(400, rejection), .response(try sseFinal(firstAnswer))],
            archiveEnabled: true, summaryReply: try growthSummary(pastText))
        defer { session.invalidateAndCancel(); Wire.remove(host) }
        let firstResult = try await f.run(firstTurn, prepared: first, transport: transport, agentMode: .plan, nativeTools: [])
        #expect(firstResult == .finalAnswer)
        let pastPosts = Wire.bodies(host)
        try #require(pastPosts.count == 2 && fallback.attempts.withLock { $0 } == 1)
        let firstRaw = try messages(pastPosts[0])
        let firstCompacted = try messages(pastPosts[1])
        try #require(firstRaw.count == 6 && firstCompacted.count == 5)
        #expect(Array(firstCompacted.dropFirst(2)) == Array(firstRaw.dropFirst(3)))
        let firstSaved = try f.finish(firstTurn, prepared: first, final: firstAnswer)
        let historicalRows = firstSaved.entries.map(\.record.id)
        let historicalBodies = firstSaved.entries.map(\.record.content)
        let initialJournal = try archiveRows(f)
        try #require(initialJournal.count == 1)
        #expect(initialJournal[0].state == "accepted")
        #expect(initialJournal[0].response != nil)
        #expect(initialJournal[0].source.groups.count == 1)

        session.invalidateAndCancel()
        Wire.remove(host)
        f.reopen()
        let secondAnswer = "Second new ordinary answer after growth"
        let secondSummary = "First and second original complete historical intervals confirmed."
        let (nextTurn, next) = try await f.prepare(id: "growth-next", text: "Second current request")
        let raw = try DirectChatClient.requestBody(model: "oag09-fixture-model", messages: next.messages,
            parameters: .init(maxTokens: 64), stream: true, tools: []).encoded()
        let rawMessages = try messages(raw)
        try #require(rawMessages.count == 8)
        var archivedObject = try #require(JSONValue.parsedIfJSON(raw)?.objectValue)
        archivedObject["messages"] = .array(firstCompacted + Array(rawMessages.suffix(2)))
        let archived = try JSONValue.object(archivedObject).encoded()
        let capacity = knownCapacity ? try archiveGrowthCapacity(raw: raw, archived: archived, binding: next) : .unknown
        let (h2, s2, t2, f2) = f.makeTransport(prepared: next,
            steps: [.rejected(400, rejection), .response(try sseFinal(secondAnswer))], archiveEnabled: true,
            hostOverride: host, summaryReply: try growthSummary(secondSummary), capacity: capacity)
        defer { s2.invalidateAndCancel(); Wire.remove(h2) }

        if !knownCapacity {
            do {
                _ = try await f.run(nextTurn, prepared: next, transport: t2, agentMode: .plan, nativeTools: [])
                Issue.record("An unknown raw budget must not authorize an archived-overflow summary")
            } catch { #expect(error is OrdinaryCompactionInterrupted) }
            #expect(Wire.bodies(h2) == [archived])
            #expect(f2.attempts.withLock { $0 } == 0)
            let stopped = try f.snapshot(next)
            #expect(Array(stopped.entries.prefix(historicalRows.count)).map(\.record.id) == historicalRows)
            #expect(Array(stopped.entries.prefix(historicalBodies.count)).map(\.record.content) == historicalBodies)
            #expect(stopped.recordedTurns.last?.turn.state != .completed)
            let unchangedJournal = try archiveRows(f)
            #expect(unchangedJournal.count == 1 && unchangedJournal.first?.state == "accepted")
            return
        }

        let result = try await f.run(nextTurn, prepared: next, transport: t2, agentMode: .plan, nativeTools: [])
        #expect(result == .finalAnswer)
        let posts = Wire.bodies(h2)
        try #require(posts.count == 2 && f2.attempts.withLock { $0 } == 1)
        #expect(posts[0] == archived && !posts.contains(raw))
        #expect(posts[1].count < posts[0].count && posts[1].count < raw.count)
        let grown = try messages(posts[1])
        let summary = try #require(f2.bodies.withLock { $0.first })
        let data = try #require(JSONValue.parsedIfJSON(summary)?["messages"]?.arrayValue?.last?["content"]?.stringValue)
        let actualInterval = try #require(JSONValue.parsedIfJSON(Data(data.utf8))?.arrayValue)
        #expect(actualInterval == Array(rawMessages[1..<5]))
        #expect(grown.first == rawMessages.first && Array(grown.dropFirst(2)) == Array(rawMessages.dropFirst(5)))
        #expect(grown[1]["role"]?.stringValue == "assistant")
        #expect(grown[1]["content"]?.stringValue?.contains(secondSummary) == true)
        let saved = try f.finish(nextTurn, prepared: next, final: secondAnswer)
        #expect(Array(saved.entries.prefix(historicalRows.count)).map(\.record.id) == historicalRows)
        #expect(Array(saved.entries.prefix(historicalBodies.count)).map(\.record.content) == historicalBodies)
        #expect(saved.recordedTurns.map(\.turn.state) == [.completed, .completed])
        let journal = try archiveRows(f)
        try #require(journal.count == 2)
        #expect(journal.map(\.state) == ["accepted", "accepted"])
        let fresh = journal[1].source
        let receipt = try #require(journal[1].response)
        #expect(fresh.turn == next.binding.turn.ordinaryWireAttemptID)
        #expect(fresh.bodyDigest == OrdinaryCompactionPhysicalEvidence.digest(raw))
        #expect(fresh.bodyDigest != OrdinaryCompactionPhysicalEvidence.digest(archived))
        #expect(fresh.bodyBytes == raw.count && fresh.groups.count == 2)
        #expect(Array(fresh.groups.prefix(1)) == initialJournal[0].source.groups)
        #expect(receipt.summaryBodyDigest == OrdinaryCompactionPhysicalEvidence.digest(summary))
        #expect(receipt.successorBodyDigest == OrdinaryCompactionPhysicalEvidence.digest(posts[1]))
        #expect(receipt.summary.kind == "textStop" && receipt.summary.framing == "completion")
        #expect(receipt.successor.kind == "textStop" && receipt.successor.framing == "sse")
        #expect(receipt.successorCommand != fresh.physicalRequest)

        // Physical summary and successor must have been durably accepted, not
        // merely retained by the preceding in-memory transport object.
        s2.invalidateAndCancel()
        Wire.remove(h2)
        f.reopen()
        let (thirdTurn, third) = try await f.prepare(id: "growth-reuse", text: "Third current request")
        let (h3, s3, t3, f3) = f.makeTransport(prepared: third, steps: [.response(try sseFinal("Third answer"))],
            archiveEnabled: true, hostOverride: host)
        defer { s3.invalidateAndCancel(); Wire.remove(h3) }
        let thirdResult = try await f.run(thirdTurn, prepared: third, transport: t3, agentMode: .plan, nativeTools: [])
        #expect(thirdResult == .finalAnswer)
        let thirdPosts = Wire.bodies(h3)
        try #require(thirdPosts.count == 1)
        let reused = try messages(thirdPosts[0])
        #expect(Array(reused.prefix(grown.count)) == grown && reused.count == grown.count + 2)
        #expect(f3.attempts.withLock { $0 } == 0)
        let final = try f.finish(thirdTurn, prepared: third, final: "Third answer")
        #expect(final.recordedTurns.map(\.turn.state) == [.completed, .completed, .completed])
        #expect(Array(final.entries.prefix(historicalBodies.count)).map(\.record.content) == historicalBodies)
        #expect(f.reads.paths.withLock { $0.isEmpty })
    }

    @Test("Stop after durable reservation and actual pending summary never posts successor or replays on reopen")
    func durableSummaryStopConsumesJournalWithoutAcceptingOrReplaying() async throws {
        let f = try Fixture(isProjectless: true, seedPairs: 2, seedReplyRepeat: 100)
        defer { f.cleanup() }
        let rejection = #"{"error":{"type":"invalid_request_error","param":"messages","code":"context_length_exceeded","message":"Synthetic context rejection"}}"#
        let (turn, prepared) = try await f.prepare(id: "durable-stop", text: "Current request interrupted by Stop")
        let before = try f.snapshot(prepared)
        let originalRows = Array(before.entries.prefix(4)).map(\.record.id)
        let originalBodies = Array(before.entries.prefix(4)).map(\.record.content)
        let (host, session, transport, summary) = f.makeTransport(prepared: prepared,
            steps: [.rejected(400, rejection)], archiveEnabled: true, holdSummary: true)
        defer { session.invalidateAndCancel(); Wire.remove(host) }
        let pending = Task { try await f.run(turn, prepared: prepared, transport: transport, agentMode: .plan, nativeTools: []) }
        defer { pending.cancel() }

        // Observe the actual summary POST boundary, not a sleep or inferred
        // reservation. Reserve has already committed before this POST.
        for _ in 0..<500 {
            if summary.bodies.withLock({ !$0.isEmpty }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let ordinaryPosts = Wire.bodies(host)
        try #require(ordinaryPosts.count == 1 && summary.attempts.withLock { $0 } == 1)
        let expected = try wirePrefix(prepared)
        #expect(try messages(ordinaryPosts[0]) == expected)
        let pendingSummary = try #require(summary.bodies.withLock { $0.first })
        let rawSummary = try #require(JSONValue.parsedIfJSON(pendingSummary))
        #expect(rawSummary["tools"] == nil && rawSummary["stream"]?.boolValue == false)
        let reserved = try archiveRows(f)
        try #require(reserved.count == 1)
        #expect(reserved[0].state == "reserved" && reserved[0].response == nil)
        #expect(reserved[0].source.turn == turn.ordinaryWireAttemptID)
        #expect(reserved[0].source.bodyDigest == OrdinaryCompactionPhysicalEvidence.digest(ordinaryPosts[0]))

        _ = f.store.stopAssistantReply(for: turn, phases: f.phases, streamingText: "",
            placeholder: "STOPPED_DURING_HOST_SUMMARY", finish: { f.phases.move(to: .cancelled, for: $0) })
        #expect(f.phases.phase(for: f.owner.sessionID) == .cancelled)
        pending.cancel()
        await #expect(throws: (any Error).self) { try await pending.value }
        #expect(Wire.bodies(host) == ordinaryPosts)
        #expect(summary.attempts.withLock { $0 } == 1)
        let stopped = try f.snapshot(prepared)
        #expect(stopped.recordedTurns.last?.turn.state == .interrupted)
        #expect(stopped.recordedTurns.last?.isCurrent == true)
        #expect(Array(stopped.entries.prefix(4)).map(\.record.id) == originalRows)
        #expect(Array(stopped.entries.prefix(4)).map(\.record.content) == originalBodies)
        let consumed = try archiveRows(f)
        try #require(consumed.count == 1)
        #expect(consumed[0].state == "abandoned" && consumed[0].response == nil)
        #expect(consumed[0].source == reserved[0].source)
        f.store.unbindOrdinaryWirePresentation(prepared.binding)

        // A new explicit, independently authorized human turn may send the
        // complete raw history. The stopped summary is neither accepted nor
        // reconstructed as a new permission/POST by reopening the same DB.
        session.invalidateAndCancel()
        Wire.remove(host)
        f.reopen()
        let (newTurn, resumed) = try await f.prepare(id: "durable-stop-resume", text: "New explicit request after reopening")
        let full = try wirePrefix(resumed)
        let (h2, s2, t2, summary2) = f.makeTransport(prepared: resumed,
            steps: [.response(try sseFinal("New ordinary response"))], archiveEnabled: true, hostOverride: host)
        defer { s2.invalidateAndCancel(); Wire.remove(h2) }
        let result = try await f.run(newTurn, prepared: resumed, transport: t2, agentMode: .plan, nativeTools: [])
        #expect(result == .finalAnswer)
        let after = Wire.bodies(h2)
        try #require(after.count == 1)
        #expect(try messages(after[0]) == full)
        #expect(summary2.attempts.withLock { $0 } == 0)
        #expect(!full.contains { $0["content"]?.stringValue?.hasPrefix("[myCoder host compaction record:") == true })
        let saved = try f.finish(newTurn, prepared: resumed, final: "New ordinary response")
        #expect(saved.recordedTurns.map(\.turn.state) == [.interrupted, .completed])
        #expect(Array(saved.entries.prefix(4)).map(\.record.id) == originalRows)
        #expect(Array(saved.entries.prefix(4)).map(\.record.content) == originalBodies)
        let reopened = try archiveRows(f)
        #expect(reopened.count == 1 && reopened.first?.state == "abandoned" && reopened.first?.response == nil)
        #expect(reopened.first?.source == reserved[0].source)
        #expect(f.reads.paths.withLock { $0.isEmpty })
    }

    @Test("Bound background raw ordinary send survives an empty archive lookup; stale archive reuse is denied")
    func archiveLookupPreservesBackgroundRawButRejectsStaleReuse() async throws {
        let f = try Fixture(isProjectless: true, seedPairs: 2, seedReplyRepeat: 100)
        defer { f.cleanup() }
        let (backgroundTurn, background) = try await f.prepare(id: "background-raw", text: "Bound raw question")
        let (host, session, transport, fallback) = f.makeTransport(prepared: background,
            steps: [.response(try sseFinal("Bound raw answer"))], archiveEnabled: true, recoveryDenied: true)
        defer { session.invalidateAndCancel(); Wire.remove(host) }
        let rawResult = try await f.run(backgroundTurn, prepared: background, transport: transport,
                                        agentMode: .plan, nativeTools: [])
        #expect(rawResult == .finalAnswer)
        let rawPosts = Wire.bodies(host)
        try #require(rawPosts.count == 1)
        let rawActual = try messages(rawPosts[0])
        let rawExpected = try wirePrefix(background)
        #expect(rawActual == rawExpected)
        #expect(fallback.attempts.withLock { $0 } == 0)
        _ = try f.finish(backgroundTurn, prepared: background, final: "Bound raw answer")
        #expect(try archiveRows(f).isEmpty)

        // A separate current valid ordinary turn establishes an accepted
        // archive. The previous raw background answer stays in full history.
        session.invalidateAndCancel()
        Wire.remove(host)
        let (acceptedTurn, accepted) = try await f.prepare(id: "background-archive", text: "Question needing compaction")
        let reject = #"{"error":{"type":"invalid_request_error","param":"messages","code":"context_length_exceeded"}}"#
        let (h2, s2, t2, f2) = f.makeTransport(prepared: accepted,
            steps: [.rejected(400, reject), .response(try sseFinal("Archive accepted answer"))],
            archiveEnabled: true, hostOverride: host, summaryReply: try growthSummary("Verified earlier history."))
        defer { s2.invalidateAndCancel(); Wire.remove(h2) }
        let acceptedResult = try await f.run(acceptedTurn, prepared: accepted, transport: t2,
                                             agentMode: .plan, nativeTools: [])
        #expect(acceptedResult == .finalAnswer)
        #expect(Wire.bodies(h2).count == 2 && f2.attempts.withLock { $0 } == 1)
        let saved = try f.finish(acceptedTurn, prepared: accepted, final: "Archive accepted answer")
        let priorIDs = saved.entries.map(\.record.id)
        let priorBodies = saved.entries.map(\.record.content)
        let prior = try archiveRows(f)
        try #require(prior.count == 1 && prior[0].state == "accepted")

        s2.invalidateAndCancel()
        Wire.remove(h2)
        f.reopen()
        let (staleTurn, stale) = try await f.prepare(id: "background-stale", text: "Fresh bound request, stale recovery visit")
        let (h3, s3, t3, f3) = f.makeTransport(prepared: stale, steps: [.response(try sseFinal("must not be sent"))],
            archiveEnabled: true, hostOverride: host, recoveryDenied: true)
        defer { s3.invalidateAndCancel(); Wire.remove(h3) }
        do {
            _ = try await f.run(staleTurn, prepared: stale, transport: t3, agentMode: .plan, nativeTools: [])
            Issue.record("Stale recovery authorization must not silently reuse an old archive")
        } catch { #expect(error is DirectRouteInvalidated) }
        #expect(Wire.bodies(h3).isEmpty && f3.attempts.withLock { $0 } == 0)
        let final = try f.snapshot(stale)
        #expect(Array(final.entries.prefix(priorIDs.count)).map(\.record.id) == priorIDs)
        #expect(Array(final.entries.prefix(priorBodies.count)).map(\.record.content) == priorBodies)
        let stillAccepted = try archiveRows(f)
        #expect(stillAccepted.count == 1 && stillAccepted.first?.state == "accepted")
        #expect(stillAccepted.first?.source == prior[0].source)
        #expect(f.reads.paths.withLock { $0.isEmpty })
    }
}
