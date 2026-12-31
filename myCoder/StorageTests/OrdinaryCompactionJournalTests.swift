import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@MainActor
@Suite("Durable ordinary compaction archive", .serialized)
struct OrdinaryCompactionJournalTests {
    private typealias Wire = OrdinaryWireHistory
    private typealias Policy = OrdinaryEstimatedCompactionFallback
    private typealias Archive = OrdinaryCompactionArchiveEvidence
    private typealias Physical = OrdinaryCompactionPhysicalEvidence
    private let endpoint = Data("synthetic-direct-endpoint".utf8)
    private let harness = "Synthetic stable harness"

    @Test("Reservation survives private file reopen and is not reusable")
    func reservedReopen() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-compaction-reserved")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: url)
        let f = try fixture(db)
        let command = UUID(), logical = UUID()
        let r = try reserve(f, command: command, logical: logical)
        #expect(throws: OrdinaryCompactionJournalError.duplicateReservation) {
            _ = try reserve(f, command: UUID(), logical: UUID())
        }
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "reserved")
        let count = try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64
        db.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: url)
        defer { reopened.disconnectForReset() }
        let current = try #require(reopened.db)
        #expect(try current.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 1)
        #expect(try current.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "reserved")
        #expect(try current.scalar("SELECT COUNT(*) FROM messages") as? Int64 == count)
        #expect(throws: OrdinaryWireLedgerError.staleStorage) { try reopened.abandonOrdinaryCompaction(r) }
        let generation = try #require(reopened.startupReadReceipt)
        let stamp = try #require(reopened.localCommandStorageStamp(expectedGeneration: generation))
        _ = try reopened.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
            attemptID: f.request.owner.turnID, expectedRevision: 0, expectedStorage: stamp, confirmedNoLiveAttempt: true)
        // An explicit same-row new attempt is legitimate, but it may not
        // reuse the old consumed logical request after a fresh generation.
        let user = Wire.CurrentUser(sessionID: f.owner.sessionID, rowID: "human", content: .init("Current user"))
        let retry = try reopened.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
            priorAttemptID: f.request.owner.turnID, expectedRevision: 1, expectedBodyRevision: -1,
            expectedStorage: stamp, currentUser: user, rawAuthoredText: "Current user",
            knownNotices: [], confirmedNoLiveAttempt: true)
        let attempt = Wire.Owner(sessionID: f.owner.sessionID, userID: "human", assistantID: "assistant", attemptID: UUID())
        _ = try reopened.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: .init(owner: attempt, state: .inFlight, events: [.init(ordinal: 0, event: .user(user.content))]),
            owner: f.owner, expectedStorage: stamp, authoredProof: retry.authoredProof, retrying: retry)
        let old = f.request.owner
        let newOwner = OrdinaryContextOverflowClassifier.Owner(chatID: old.chatID, turnID: attempt.attemptID,
            requestID: UUID(), attemptID: UUID(), routeEpochID: UUID(), providerID: old.providerID, modelID: old.modelID)
        let newRequest = Policy.Request(owner: newOwner, encodedBody: f.request.encodedBody, layout: f.request.layout,
            limits: f.request.limits, trigger: try trigger(newOwner, body: f.request.encodedBody))
        #expect(throws: OrdinaryCompactionJournalError.duplicateReservation) {
            _ = try reopened.reserveOrdinaryCompaction(owner: f.owner, expectedStorage: stamp,
                authoredProof: retry.authoredProof, request: newRequest, logicalRequest: logical, endpoint: endpoint,
                dialect: .native, systemPrompt: harness, summaryCommand: UUID(), summaryBody: f.summaryBody)
        }
        #expect(try current.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 1)
    }

    @Test("Only exact physically claimed successor can accept; raw SQL history remains unchanged")
    func acceptsExactPhysical() throws {
        let f = try fixture(DatabaseManager.createInMemory())
        let command = UUID(), logical = UUID(), reservation = try reserve(f, command: command, logical: logical)
        let sql = try #require(f.db.db)
        let before = try rawRows(sql)
        var next = f.request.owner
        next = .init(chatID: next.chatID, turnID: next.turnID, requestID: UUID(), attemptID: UUID(),
                     routeEpochID: next.routeEpochID, providerID: next.providerID, modelID: next.modelID)
        let summary = "A short synthetic factual checkpoint"
        let body = try #require(Policy.replacementBody(for: f.plan, summaryText: summary))
        let prepared = Policy.Prepared(sourceOwner: f.request.owner, newOwner: next,
            compactedGroupIDs: f.plan.compactedGroupIDs, preservedGroupIDs: f.plan.preservedGroupIDs,
            summaryText: summary, encodedBody: body, compactionsUsed: 1)
        let badSummary = Physical.Capture(owner: f.request.owner, kind: .summary,
            commandID: command, expectedBody: Data("wrong".utf8))
        let actualSuccessor = Physical.Capture(owner: next, kind: .successor,
            commandID: next.requestID, expectedBody: body)
        _ = try #require(actualSuccessor.claim(actualBody: body))
        let terminal = try Self.verifiedFixtureTerminal("Synthetic successor")
        let successor = try #require(actualSuccessor.confirmResponse(terminal))
        _ = try #require(badSummary.claim(actualBody: Data("wrong".utf8)))
        let badTerminal = try Self.verifiedFixtureTerminal(summary)
        let badResponse = try #require(badSummary.confirmResponse(badTerminal))
        let wrong = try #require(Physical.acceptedAfterVerifiedResponses(
            summary: badResponse, successor: successor, summaryText: summary))
        #expect(throws: OrdinaryCompactionJournalError.invalidPhysicalReceipt) {
            _ = try f.db.acceptOrdinaryCompaction(reservation, authoredProof: f.proof, request: f.request,
                prepared: prepared, endpoint: endpoint, systemPrompt: harness, physical: wrong)
        }
        let actualSummary = Physical.Capture(owner: f.request.owner, kind: .summary,
            commandID: command, expectedBody: f.summaryBody)
        _ = try #require(actualSummary.claim(actualBody: f.summaryBody))
        let summaryTerminal = try Self.verifiedFixtureTerminal(summary)
        let summaryResponse = try #require(actualSummary.confirmResponse(summaryTerminal))
        let receipt = try #require(Physical.acceptedAfterVerifiedResponses(
            summary: summaryResponse, successor: successor, summaryText: summary))
        #expect(actualSummary.claim(actualBody: f.summaryBody) == nil)
        _ = try f.db.acceptOrdinaryCompaction(reservation, authoredProof: f.proof, request: f.request,
            prepared: prepared, endpoint: endpoint, systemPrompt: harness, physical: receipt)
        #expect(try sql.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "accepted")
        #expect(try rawRows(sql) == before)
        let archivedValue = try sql.scalar("SELECT accepted_response FROM ordinary_compaction_archive")
        let archivedBytes = try #require(archivedValue as? Blob)
        let archived = try JSONDecoder().decode(OrdinaryCompactionArchivedResponse.self, from: Data(archivedBytes.bytes))
        #expect(archived.summary.kind == "textStop" && archived.successor.kind == "textStop")
        #expect(archived.summary.payloadDigest == receipt.summaryResponse.terminal.payloadDigest)
        #expect(!String(decoding: archivedBytes.bytes, as: UTF8.self).contains(summary))
        #expect(throws: OrdinaryCompactionJournalError.staleReservation) {
            _ = try f.db.acceptOrdinaryCompaction(reservation, authoredProof: f.proof, request: f.request,
                prepared: prepared, endpoint: endpoint, systemPrompt: harness, physical: receipt)
        }
        try f.db.insertSession(id: "foreign-chat", projectId: f.owner.storedProjectID, title: "Foreign",
                               directory: f.owner.storedDirectory)
        try f.db.insertMessage(id: "foreign-message", sessionId: "foreign-chat", role: "user", content: "Foreign")
        try sql.run("UPDATE messages SET created_at=0 WHERE id='foreign-message'")
        try f.db.deleteMessage(id: "foreign-message")
        #expect(try sql.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "accepted")
        // Explicit deletion of an older raw source must not retain its summary.
        try f.db.deleteMessage(id: "old-user-0")
        #expect(try sql.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "abandoned")
        #expect(try sql.scalar("SELECT replacement_payload FROM ordinary_compaction_archive") == nil)
        #expect(try sql.scalar("SELECT accepted_response FROM ordinary_compaction_archive") == nil)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages WHERE id='old-assistant-0'") as? Int64 == 1)
        try f.db.deleteMessage(id: f.proof.assistantID)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 0)
    }

    @Test("Caller-edited group body cannot reserve even with plausible IDs and overflow evidence")
    func editedSourceDenied() throws {
        let f = try fixture(DatabaseManager.createInMemory())
        let value = try #require(JSONValue.parsedIfJSON(f.request.encodedBody))
        var object = try #require(value.objectValue)
        var messages = try #require(object["messages"]?.arrayValue)
        messages[1] = ["role":"user","content":"changed old body"]
        object["messages"] = .array(messages)
        let changed = try JSONValue.object(object).encoded()
        let bad = Policy.Request(owner: f.request.owner, encodedBody: changed, layout: f.request.layout,
            limits: f.request.limits, trigger: try trigger(f.request.owner, body: changed))
        #expect(throws: OrdinaryCompactionJournalError.invalidSource) {
            _ = try f.db.reserveOrdinaryCompaction(owner: f.owner, expectedStorage: f.storage, authoredProof: f.proof,
                request: bad, logicalRequest: UUID(), endpoint: endpoint, dialect: .native, systemPrompt: harness,
                summaryCommand: UUID(), summaryBody: f.summaryBody)
        }
    }

    @Test("Only the fixed tool-free bounded summary command can consume a durable reservation",
          arguments: ["system", "tools", "temperature", "maxTokens"])
    func rejectsUnapprovedSummaryCommandBeforeReservation(field: String) throws {
        let f = try fixture(DatabaseManager.createInMemory())
        let sql = try #require(f.db.db)
        let rawBefore = try rawRows(sql)
        let ledgerBefore = try ledgerRows(sql)
        let value = try #require(JSONValue.parsedIfJSON(f.summaryBody))
        var object = try #require(value.objectValue)
        switch field {
        case "system":
            var messages = try #require(object["messages"]?.arrayValue)
            messages[0] = ["role": "system", "content": "Unapproved synthetic instruction"]
            object["messages"] = .array(messages)
        case "tools":
            object["tools"] = .array([])
        case "temperature":
            object["temperature"] = .number(0)
        default:
            object["max_tokens"] = .number(8193)
        }
        let invalidSummary = try JSONValue.object(object).encoded()
        let logical = UUID(), command = UUID()
        #expect(throws: OrdinaryCompactionJournalError.invalidSource) {
            _ = try f.db.reserveOrdinaryCompaction(owner: f.owner, expectedStorage: f.storage, authoredProof: f.proof,
                request: f.request, logicalRequest: logical, endpoint: endpoint, dialect: .native, systemPrompt: harness,
                summaryCommand: command, summaryBody: invalidSummary)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 0)
        #expect(try rawRows(sql) == rawBefore)
        #expect(try ledgerRows(sql) == ledgerBefore)
        // Refusal did not consume the logical request or mutate the source.
        // The same exact valid command may reserve it once, no POST here.
        _ = try reserve(f, command: command, logical: logical)
        #expect(try sql.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "reserved")
        #expect(try rawRows(sql) == rawBefore)
        #expect(try ledgerRows(sql) == ledgerBefore)
    }

    @Test("Accepted checkpoint survives reopen and applies only to fresh exact owner/prefix and route")
    func acceptedReopenReapply() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-compaction-accepted")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: url)
        let f = try fixture(db)
        let command = UUID(), reservation = try reserve(f, command: command, logical: UUID())
        let a = f.request.owner
        let next = OrdinaryContextOverflowClassifier.Owner(chatID: a.chatID, turnID: a.turnID, requestID: UUID(),
            attemptID: UUID(), routeEpochID: a.routeEpochID, providerID: a.providerID, modelID: a.modelID)
        let text = "Preserved facts from the old groups"
        let body = try #require(Policy.replacementBody(for: f.plan, summaryText: text))
        let prepared = Policy.Prepared(sourceOwner: a, newOwner: next, compactedGroupIDs: f.plan.compactedGroupIDs,
            preservedGroupIDs: f.plan.preservedGroupIDs, summaryText: text, encodedBody: body, compactionsUsed: 1)
        let summaryCapture = Physical.Capture(owner: a, kind: .summary, commandID: command, expectedBody: f.summaryBody)
        let retryCapture = Physical.Capture(owner: next, kind: .successor, commandID: next.requestID, expectedBody: body)
        _ = try #require(summaryCapture.claim(actualBody: f.summaryBody))
        _ = try #require(retryCapture.claim(actualBody: body))
        let summaryTerminal = try Self.verifiedFixtureTerminal(text)
        let successorTerminal = try Self.verifiedFixtureTerminal("Synthetic successor")
        let summaryResponse = try #require(summaryCapture.confirmResponse(summaryTerminal))
        let successorResponse = try #require(retryCapture.confirmResponse(successorTerminal))
        let receipt = try #require(Physical.acceptedAfterVerifiedResponses(
            summary: summaryResponse, successor: successorResponse, summaryText: text))
        _ = try db.acceptOrdinaryCompaction(reservation, authoredProof: f.proof, request: f.request,
            prepared: prepared, endpoint: endpoint, systemPrompt: harness, physical: receipt)
        let previousOwner = Wire.Owner(sessionID: f.owner.sessionID, userID: "human", assistantID: "assistant", attemptID: a.turnID)
        let events: [Wire.StampedEvent] = [.init(ordinal: 0, event: .user(.init("Current user"))),
                                           .init(ordinal: 1, event: .assistant(.init("Complete answer")))]
        _ = try db.checkpointOrdinaryWireHistory(previousRevision: 0, revision: 1,
            turn: .init(owner: previousOwner, state: .inFlight, events: events), owner: f.owner,
            expectedStorage: f.storage, authoredProof: f.proof)
        _ = try db.checkpointOrdinaryWireHistory(previousRevision: 1, revision: 2,
            turn: .init(owner: previousOwner, state: .completed, events: events), owner: f.owner,
            expectedStorage: f.storage, authoredProof: f.proof)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: f.owner.storedDirectory))
        #expect(bridge.saveOrdinaryWireMessage(Message(id: "assistant", role: .assistant, content: "Complete answer",
            isFinished: true), owner: f.owner, attemptID: a.turnID, expectedStorage: f.storage, bodyRevision: 0))
        db.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: url)
        defer { reopened.disconnectForReset() }
        try reopened.insertMessage(id: "fresh-user", sessionId: f.owner.sessionID, role: "user", content: "New human")
        try reopened.insertMessage(id: "fresh-assistant", sessionId: f.owner.sessionID, role: "assistant", content: "", isFinished: false)
        let generation = try #require(reopened.startupReadReceipt)
        let stamp = try #require(reopened.localCommandStorageStamp(expectedGeneration: generation))
        let snapshot = try reopened.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: stamp, includeOrdinaryWireLedger: true)
        let current = Wire.CurrentUser(sessionID: f.owner.sessionID, rowID: "fresh-user", content: .init("New human"))
        let projected = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: f.owner, expectedStorage: stamp,
            currentUser: current, boundary: .persistedCurrentTurn(rawAuthoredText: "New human", assistantID: "fresh-assistant",
                assistantPlaceholderBody: "", knownNotices: []))
        let proof = try #require(projected.currentAuthoredProof)
        let fresh = Wire.Owner(sessionID: f.owner.sessionID, userID: current.rowID, assistantID: "fresh-assistant", attemptID: UUID())
        _ = try reopened.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: .init(owner: fresh, state: .inFlight, events: [.init(ordinal: 0, event: .user(current.content))]),
            owner: f.owner, expectedStorage: stamp, authoredProof: proof)
        let exact = try Wire.projectWithLayout(projected.prior, currentUser: current, systemPrompt: harness, dialect: .native)
        let physical = OrdinaryContextOverflowClassifier.Owner(chatID: a.chatID, turnID: fresh.attemptID,
            requestID: UUID(), attemptID: UUID(), routeEpochID: UUID(), providerID: a.providerID, modelID: a.modelID)
        let newBody = try JSONValue.object([
            "model":"fake-model", "messages":.array(exact.entries.map { $0.message.openAIWireJSON() }),
            "stream":true,"max_tokens":256
        ]).encoded()
        let layout = Policy.Layout(leadingMessageCount: exact.leadingMessageCount, priorGroups: exact.priorGroups,
                                   trailingMessageCount: 1)
        let sql = try #require(reopened.db), before = try rawRows(sql)
        let candidate = try reopened.reapplyOrdinaryCompactionArchive(owner: f.owner, storage: stamp,
            authoredProof: proof, physicalOwner: physical, endpoint: endpoint, dialect: .native, systemPrompt: harness,
            body: newBody, layout: layout)
        let reapply = try #require(candidate)
        #expect(reapply.encodedBody.count < newBody.count)
        #expect(reapply.replacement.source.turn == a.turnID)
        #expect(try reopened.reapplyOrdinaryCompactionArchive(owner: f.owner, storage: stamp, authoredProof: proof,
            physicalOwner: physical, endpoint: Data("other-endpoint".utf8), dialect: .native, systemPrompt: harness,
            body: newBody, layout: layout) == nil)
        // Only this synthetic archive receipt is corrupted. Both self fields
        // agree with each other but not with the actual canonical stored frame.
        let oldResponse = try sql.scalar("SELECT accepted_response FROM ordinary_compaction_archive")
        let responseBytes = try #require(oldResponse as? Blob)
        let responseValue = try #require(JSONValue.parsedIfJSON(Data(responseBytes.bytes)))
        var object = try #require(responseValue.objectValue)
        var summaryStamp = try #require(object["summary"]?.objectValue)
        let forgedDigest = JSONValue.string(Data(repeating: 0, count: 32).base64EncodedString())
        summaryStamp["textDigest"] = forgedDigest
        object["summary"] = .object(summaryStamp)
        object["summaryTextDigest"] = forgedDigest
        let forged = try JSONDecoder().decode(OrdinaryCompactionArchivedResponse.self,
            from: JSONValue.object(object).encoded())
        let canonicalForged = try OrdinaryWireLedgerCodec.encode(forged)
        try sql.run("UPDATE ordinary_compaction_archive SET accepted_response=?",
                    Blob(bytes: Array(canonicalForged)))
        #expect(try reopened.reapplyOrdinaryCompactionArchive(owner: f.owner, storage: stamp, authoredProof: proof,
            physicalOwner: physical, endpoint: endpoint, dialect: .native, systemPrompt: harness,
            body: newBody, layout: layout) == nil)
        #expect(try sql.scalar("SELECT state FROM ordinary_compaction_archive") as? String == "accepted")
        #expect(try rawRows(sql) == before)
    }

    @Test("A private pre-v16 file receives an empty journal after its backup")
    func migrateV15() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-compaction-v15")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite"), db = DatabaseManager(preparingAt: url)
        let f = try fixture(db)
        let before: [String]
        let ledgerBefore: [String]
        do {
            let sql = try #require(db.db)
            before = try rawRows(sql)
            ledgerBefore = try ledgerRows(sql)
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>15")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(15,1704067200)")
        }
        db.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: url)
        defer { reopened.disconnectForReset() }
        #expect(reopened.startupReadReceipt != nil)
        let sql = try #require(reopened.db)
        try OrdinaryCompactionArchiveSchema.verify(on: sql)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 0)
        #expect(try rawRows(sql) == before)
        #expect(try ledgerRows(sql) == ledgerBefore)
        let backup = try Connection(url.appendingPathExtension("pre-v16-backup").path, readonly: true)
        #expect(try backup.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 15)
        #expect(try backup.scalar("SELECT name FROM sqlite_schema WHERE name='ordinary_compaction_archive'") == nil)
        #expect(try rawRows(backup) == before)
        #expect(try ledgerRows(backup) == ledgerBefore)
        _ = f
    }

    private static func verifiedFixtureTerminal(_ text: String) throws -> OrdinaryCompactionVerifiedTerminal {
        let body = try JSONValue.object(["choices": [["message": ["role":"assistant","content":.string(text)],
                                                        "finish_reason":"stop"]]]).encoded()
        return try #require(OrdinaryCompactionTerminalVerifier.verifyCompletion(body: body, status: 200,
            finishReason: "stop", text: text, nativeCalls: [], nativeProgress: false))
    }

    private struct Fixture {
        let db: DatabaseManager
        let owner: OrdinaryStoredHistoryOwner
        let storage: LocalCommandStorageStamp
        let proof: OrdinaryWireAuthoredProof
        let request: Policy.Request
        let plan: Policy.Plan
        let summaryBody: Data
    }

    private func fixture(_ db: DatabaseManager) throws -> Fixture {
        let owner = OrdinaryStoredHistoryOwner(sessionID: "compaction-chat", storedProjectID: "compaction-project",
                                               storedDirectory: "/synthetic/compaction")
        try db.insertProject(id: owner.storedProjectID, name: "Synthetic", path: owner.storedDirectory)
        try db.insertSession(id: owner.sessionID, projectId: owner.storedProjectID, title: "Synthetic", directory: owner.storedDirectory)
        for i in 0..<3 {
            try db.insertMessage(id: "old-user-\(i)", sessionId: owner.sessionID, role: "user", content: "Old question \(i)")
            try db.insertMessage(id: "old-assistant-\(i)", sessionId: owner.sessionID, role: "assistant",
                content: String(repeating: "older facts \(i) ", count: 150))
        }
        try db.insertMessage(id: "human", sessionId: owner.sessionID, role: "user", content: "Current user")
        try db.insertMessage(id: "assistant", sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
        let generation = try #require(db.startupReadReceipt)
        let stamp = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let snapshot = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: stamp, includeOrdinaryWireLedger: true)
        let current = Wire.CurrentUser(sessionID: owner.sessionID, rowID: "human", content: .init("Current user"))
        let projection = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: owner,
            expectedStorage: stamp, currentUser: current,
            boundary: .persistedCurrentTurn(rawAuthoredText: "Current user", assistantID: "assistant",
                assistantPlaceholderBody: "", knownNotices: []))
        let proof = try #require(projection.currentAuthoredProof)
        let attempt = UUID(), wireOwner = Wire.Owner(sessionID: owner.sessionID, userID: "human", assistantID: "assistant", attemptID: attempt)
        _ = try db.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: .init(owner: wireOwner, state: .inFlight, events: [.init(ordinal: 0, event: .user(current.content))]),
            owner: owner, expectedStorage: stamp, authoredProof: proof)
        let exact = try Wire.projectWithLayout(projection.prior, currentUser: current, systemPrompt: harness, dialect: .native)
        let physical = OrdinaryContextOverflowClassifier.Owner(chatID: Data(owner.sessionID.utf8), turnID: attempt,
            requestID: UUID(), attemptID: UUID(), routeEpochID: UUID(), providerID: Data("fake-provider".utf8),
            modelID: Data("fake-model".utf8))
        let body = try JSONValue.object([
            "model": "fake-model", "messages": .array(exact.entries.map { $0.message.openAIWireJSON() }),
            "stream": true, "max_tokens": 256
        ]).encoded()
        let layout = Policy.Layout(leadingMessageCount: exact.leadingMessageCount, priorGroups: exact.priorGroups,
                                   trailingMessageCount: 1)
        let request = Policy.Request(owner: physical, encodedBody: body, layout: layout,
            limits: .init(maximumSourceBytes: 65_536, maximumSummaryMessageBytes: 1024),
            trigger: try trigger(physical, body: body))
        guard case .compact(let plan) = Policy.decide(request, currentOwner: physical) else {
            throw OrdinaryCompactionJournalError.invalidSource
        }
        let summaryBody = try JSONValue.object([
            "model":"fake-model","messages":[["role":"system","content":.string(Archive.summarySystemInstruction)],
            ["role":"user","content":.string(String(decoding: plan.summarySource, as: UTF8.self))]],
            "stream":false,"max_tokens":256
        ]).encoded()
        return .init(db: db, owner: owner, storage: stamp, proof: proof, request: request, plan: plan, summaryBody: summaryBody)
    }

    private func reserve(_ f: Fixture, command: UUID, logical: UUID) throws -> OrdinaryCompactionReservation {
        try f.db.reserveOrdinaryCompaction(owner: f.owner, expectedStorage: f.storage, authoredProof: f.proof,
            request: f.request, logicalRequest: logical, endpoint: endpoint, dialect: .native, systemPrompt: harness,
            summaryCommand: command, summaryBody: f.summaryBody)
    }

    private func trigger(_ owner: OrdinaryContextOverflowClassifier.Owner, body: Data) throws -> Policy.Trigger {
        let error = Data(#"{"error":{"code":"context_length_exceeded","type":"invalid_request_error"}}"#.utf8)
        let observation = OrdinaryContextOverflowClassifier.Observation.httpResponse(.init(owner: owner,
            api: .openAICompatibleChatCompletions, status: 400, body: .complete(error), payloadState: .noAcceptedModelPayload))
        return .providerOverflow(receipt: try #require(OrdinaryContextOverflowClassifier.classify(observation, currentOwner: owner)),
                                 rejectedBody: body)
    }

    private func ledgerRows(_ sql: Connection) throws -> [String] {
        try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT assistant_id||':'||attempt_id||':'||incarnation||':'||writer_epoch||':'||revision||':'||body_revision
                ||':'||is_current||':'||state||':'||hex(authored_hash)||':'||hex(payload)
            FROM ordinary_wire_ledger ORDER BY assistant_id,attempt_id
            """)).compactMap { $0.first as? String }
    }

    private func rawRows(_ sql: Connection) throws -> [String] {
        try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT CAST(rowid AS TEXT)||':'||id||':'||hex(CAST(content AS BLOB))||':'||is_finished
            FROM messages ORDER BY rowid
            """)).compactMap { $0.first as? String }
    }
}
