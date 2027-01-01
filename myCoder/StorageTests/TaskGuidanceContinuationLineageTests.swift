import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("G-A2 ordinary continuation lineage from completed physical SQLite rows")
struct TaskGuidanceContinuationLineageTests {
    private typealias Wire = OrdinaryWireHistory

    @Test("Persist only original human metadata, reopen and reobserve the adjacent completed lineage without authority")
    func persistedOnlyThenReopened() throws {
        let directory = TestDatabaseScratch.runnerRoot.appendingPathComponent(
            "synthetic-guidance-lineage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("synthetic.sqlite")
        let db = DatabaseManager(preparingAt: file)
        // This test owns only its isolated temporary directory and database.
        defer {
            db.disconnectForReset()
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Could not clean synthetic guidance lineage fixture: \(error)") }
        }
        let f = try Fixture(db: db)
        let originalAnswer = try f.sql.scalar("SELECT metadata FROM messages WHERE id=?", f.assistantID) as? String
        let ledgerBytes = try #require(try f.sql.scalar("SELECT payload FROM ordinary_wire_ledger") as? Blob)
        let oldMetadata = try #require(try f.sql.scalar("SELECT metadata FROM messages WHERE id=?", f.humanID) as? String)
        let record = try db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
            candidate: f.candidate())
        #expect(record.current && record.plan.matchesOriginalRequest(f.prompt))
        #expect(record.userRowID == f.userRow && record.assistantRowID == f.assistantRow)
        #expect(record.attemptID == f.attempt && record.ledgerRevision == 2 && record.bodyRevision == 0)
        let updated = try #require(try f.sql.scalar("SELECT metadata FROM messages WHERE id=?", f.humanID) as? String)
        let old = MessageMetadataCodec.decode(oldMetadata)
        var expectedInfo = try #require(old.sendInfo)
        expectedInfo.taskGuidanceLineage = record
        #expect(MessageMetadataCodec.decode(updated).sendInfo == expectedInfo)
        #expect(MessageMetadataCodec.decode(updated).contextSummary == old.contextSummary)
        #expect(try f.sql.scalar("SELECT json_extract(metadata,'$.futureFixture.retained') FROM messages WHERE id=?", f.humanID) as? Int64 == 31)
        #expect(try f.sql.scalar("SELECT metadata FROM messages WHERE id=?", f.assistantID) as? String == originalAnswer)
        let sameLedger = try #require(try f.sql.scalar("SELECT payload FROM ordinary_wire_ledger") as? Blob)
        #expect(sameLedger.bytes == ledgerBytes.bytes)
        let changes = f.sql.totalChanges
        let idempotent = try db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
            candidate: f.candidate())
        #expect(idempotent == record)
        #expect(f.sql.totalChanges == changes)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
                candidate: f.candidate(system: "conflicting synthetic bytes"))
        }
        #expect(f.sql.totalChanges == changes)
        let new = try f.appendHuman("continue")
        #expect(try db.readOrdinaryTaskGuidanceLineageBeforeHuman(new, prompt: "continue") == record)
        #expect(try db.readOrdinaryTaskGuidanceLineageBeforeHuman(new, prompt: "do not continue") == nil)
        db.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: file)
        defer { reopened.disconnectForReset() }
        let generation = try #require(reopened.startupReadReceipt)
        let stamp = try #require(reopened.localCommandStorageStamp(expectedGeneration: generation))
        #expect(stamp != f.storage)
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) {
            try reopened.readOrdinaryTaskGuidanceLineageBeforeHuman(new, prompt: "continue")
        }
        let fresh = try reopened.readTaskGuidanceLatestHuman(owner: f.owner, expectedStorage: stamp,
            userID: new.record.id, rawAuthoredText: "continue")
        #expect(try reopened.readOrdinaryTaskGuidanceLineageBeforeHuman(fresh, prompt: "continue") == record)
    }

    @Test("Unavailable invalid lineage cannot overwrite a damaged old field, nor carry an unfinished attempt")
    func invalidDoesNotWrite() throws {
        let f = try Fixture(completed: false)
        try #require(f.bridge.saveOrdinaryWireMessage(.init(id: f.assistantID, role: .assistant,
            content: f.response, isFinished: false), owner: f.owner, attemptID: f.attempt,
            expectedStorage: f.storage, bodyRevision: 0))
        let before = f.sql.totalChanges
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try f.db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
                candidate: f.candidate())
        }
        #expect(f.sql.totalChanges == before)
        let g = try Fixture()
        try g.sql.run("UPDATE messages SET metadata=json_set(metadata,'$.sendInfo.taskGuidanceLineage',json(?)) WHERE id=?",
            #"{"version":99}"#, g.humanID)
        let damaged = try #require(try g.sql.scalar("SELECT metadata FROM messages WHERE id=?", g.humanID) as? String)
        #expect(MessageMetadataCodec.decode(damaged).sendInfo?.modelID == "synthetic-fixture")
        #expect(MessageMetadataCodec.decode(damaged).sendInfo?.taskGuidanceLineage == nil)
        let afterCorruption = g.sql.totalChanges
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try g.db.persistOrdinaryTaskGuidanceLineage(owner: g.owner, expectedStorage: g.storage,
                candidate: g.candidate())
        }
        #expect(g.sql.totalChanges == afterCorruption)
    }

    @Test("Only newest own explicit bare continuation and unedited previous authored row can reuse lineage")
    func staleOrForeignOrEditedDenied() throws {
        let f = try Fixture()
        let record = try f.db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
            candidate: f.candidate())
        let denial = try f.appendHuman("don't continue")
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(denial, prompt: "don't continue") == nil)
        try f.db.deleteMessage(id: denial.record.id)
        let foreign = try f.appendHuman("continue", owner: f.foreign)
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(foreign, prompt: "continue") == nil)
        let own = try f.appendHuman("continue")
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(own, prompt: "continue") == record)
        try f.sql.run("UPDATE message_parts SET content='Changed synthetic source' WHERE message_id=?", f.humanID)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(own, prompt: "continue")
        }
        try f.sql.run("UPDATE message_parts SET content=? WHERE message_id=?", f.prompt, f.humanID)
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(own, prompt: "continue") == record)
        let newer = try f.appendHuman("continue")
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(own, prompt: "continue") == nil)
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(newer, prompt: "continue") == nil)
    }

    @Test("A second completed genuine human continuation or explicit requirements-to-specification request preserves the same root",
          arguments: [(false, false), (true, false), (false, true)])
    func repeatedContinuationPreservesRoot(explicitStage: Bool, verifiedStack: Bool) throws {
        let mode = explicitStage ? AgentMode.plan : .build
        let label = verifiedStack ? "Swift" : nil
        let fingerprint = verifiedStack ? TaskGuidanceLineagePlanEvidence.digest("synthetic exact approved manifest witness") : nil
        let f = try Fixture(prompt: explicitStage ? "Create a new SaaS" : "Implement a Swift API",
            mode: mode, stage: explicitStage ? .init(scope: .newProduct, stage: .requirements, saasInScope: true)
                                           : .init(scope: .existingChange, stage: .implementAtom), verifiedStack: label)
        if verifiedStack {
            #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
                try f.db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
                    candidate: f.candidate())
            }
        }
        let first = try f.db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
            candidate: f.candidate(stackEvidenceSHA256: fingerprint))
        #expect(first.plan.verifiedStack == label && first.stackEvidenceSHA256 == fingerprint)
        if explicitStage {
            for wrong in ["Requirements completed", "Do not prepare the technical specification", "“Prepare the technical specification”",
                          "Prepare the technical specification for another product"] {
                let row = try f.appendHuman(wrong)
                #expect(TaskGuidanceExplicitStageTransition.recognize(wrong) == nil)
                #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(row, prompt: wrong) == nil)
                try f.db.deleteMessage(id: row.record.id)
            }
        }
        let nextText = explicitStage ? "Prepare the technical specification" : "continue"
        let next = try f.appendHuman(nextText)
        let newID = next.record.id
        let previous = try #require(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(next, prompt: nextText))
        let rootText = try #require(try f.db.ordinaryTaskGuidanceRootRequest(owner: f.owner,
            expectedStorage: f.storage, prior: previous))
        #expect(rootText == f.prompt && previous == first)
        let newTaskID = try #require(UUID(uuidString: newID))
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: UUID(), sessionID: Data(f.owner.sessionID.utf8),
            projectRoot: Data(f.owner.storedDirectory.utf8), taskID: newTaskID)
        let profile = try #require(TaskGuidanceProfile(rawValue: first.plan.profileRaw))
        let transition = TaskGuidanceExplicitStageTransition.recognize(nextText)
        let destination: TaskGuidanceStageContext
        if explicitStage {
            let approved = try #require(transition)
            destination = try #require(approved.destination(from: previous.plan.stageContext, mode: mode, priorProfile: profile))
            #expect(approved.destination(from: previous.plan.stageContext, mode: .build, priorProfile: profile) == nil)
            #expect(approved.destination(from: .init(scope: .newProduct, stage: .technicalSpecification),
                mode: mode, priorProfile: profile) == nil)
            let bare = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "continue", mode: mode,
                taskOwner: owner, context: previous.plan.stageContext, continuation: .init(owner: owner, priorProfile: profile))
            #expect(bare.receipt.explicitStageTransition == nil && bare.receipt.stageContext.stage == .requirements)
        } else { destination = previous.plan.stageContext }
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: nextText, mode: mode,
            taskOwner: owner, context: destination, verifiedStack: label,
            continuation: explicitStage ? nil : .init(owner: owner, priorProfile: profile),
            approvedStageTransition: transition)
        if explicitStage {
            #expect(plan.receipt.explicitStageTransition == .requirementsToTechnicalSpecification)
            #expect(plan.receipt.stageContext.stage == .technicalSpecification && plan.receipt.selectedCards == [.technicalSpecification])
            #expect(plan.receipt.recommendation.recommendedProfile == .projectArchitecture)
        }
        let evidence = try #require(TaskGuidanceLineagePlanEvidence(plan: plan, continuing: previous))
        #expect(first.isPrevious(of: evidence) && evidence.rootTaskID == first.plan.taskID)
        if verifiedStack {
            let changed = TaskGuidanceCardPlan.prepare(latestHumanPrompt: nextText, mode: mode,
                taskOwner: owner, context: destination, verifiedStack: "Rust",
                continuation: .init(owner: owner, priorProfile: profile))
            #expect(TaskGuidanceLineagePlanEvidence(plan: changed, continuing: previous) == nil)
        }
        let assistant = UUID().uuidString
        try f.db.insertMessage(id: assistant, sessionId: f.owner.sessionID, role: "assistant", content: "", isFinished: false)
        #expect(try f.db.matchesOrdinaryTaskGuidancePredecessor(owner: f.owner, expectedStorage: f.storage,
            userID: newID, assistantID: assistant, prompt: nextText, expected: first, authored: next))
        let snapshot = try f.db.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage)
        let assistantRow = try #require(snapshot.entries.last)
        let projection = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: f.owner,
            expectedStorage: f.storage, currentUser: .init(sessionID: f.owner.sessionID, rowID: newID, content: .init(nextText)),
            boundary: .persistedCurrentTurn(rawAuthoredText: nextText, assistantID: assistant,
                assistantPlaceholderBody: "", knownNotices: []))
        let proof = try #require(projection.currentAuthoredProof)
        let identity = Wire.Owner(sessionID: f.owner.sessionID, userID: newID, assistantID: assistant, attemptID: UUID())
        let human = Wire.StampedEvent(ordinal: 0, event: .user(.init(nextText)))
        let answerText = "Synthetic continuation answer"
        let answer = Wire.StampedEvent(ordinal: 1, event: .assistant(.init(answerText)))
        let checkpoints: [(Int, Wire.TurnState, [Wire.StampedEvent])] = [
            (0, .inFlight, [human]), (1, .inFlight, [human, answer]), (2, .completed, [human, answer])
        ]
        for (revision, state, events) in checkpoints {
            _ = try f.db.checkpointOrdinaryWireHistory(previousRevision: revision == 0 ? nil : revision - 1,
                revision: revision, turn: .init(owner: identity, state: state, events: events),
                owner: f.owner, expectedStorage: f.storage, authoredProof: proof)
        }
        try #require(f.bridge.saveOrdinaryWireMessage(.init(id: assistant, role: .assistant, content: answerText, isFinished: true),
            owner: f.owner, attemptID: identity.attemptID, expectedStorage: f.storage, bodyRevision: 0))
        func successorCandidate(_ stackFingerprint: String?) -> TaskGuidanceLineageWriteCandidate {
            .init(plan: evidence, originalUserID: newID, assistantID: assistant, attemptID: identity.attemptID,
                userRowID: next.rowID, assistantRowID: assistantRow.rowID, userCreatedAt: next.createdAtSeconds,
                assistantCreatedAt: assistantRow.createdAtSeconds, answerSHA256: TaskGuidanceLineagePlanEvidence.digest(answerText),
                appliedSystemSHA256: TaskGuidanceLineagePlanEvidence.digest("Second synthetic system"),
                stackEvidenceSHA256: stackFingerprint)
        }
        if verifiedStack {
            #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
                try f.db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
                    candidate: successorCandidate(TaskGuidanceLineagePlanEvidence.digest("Changed same-label manifest bytes")))
            }
        }
        let saved = try f.db.persistOrdinaryTaskGuidanceLineage(owner: f.owner, expectedStorage: f.storage,
            candidate: successorCandidate(fingerprint))
        #expect(saved.stackEvidenceSHA256 == fingerprint)
        #expect(saved.plan.rootTaskID == first.plan.rootTaskID && saved.plan.taskID == newTaskID)
        #expect(saved.plan.stageContext == destination)
        #expect(saved.plan.previous?.stageTransition == transition)
        let third = try f.appendHuman("continue")
        #expect(try f.db.readOrdinaryTaskGuidanceLineageBeforeHuman(third, prompt: "continue") == saved)
        #expect(try f.db.ordinaryTaskGuidanceRootRequest(owner: f.owner, expectedStorage: f.storage, prior: saved) == f.prompt)
        let rows = try f.db.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage)
        #expect(rows.entries.map { $0.record.content } == [f.prompt, f.response, nextText, answerText, "continue"])
    }

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let bridge: DatabaseBridge
        let owner = OrdinaryStoredHistoryOwner(sessionID: "synthetic-guidance-chat",
            storedProjectID: "/synthetic-guidance", storedDirectory: "/synthetic-guidance")
        var foreign: OrdinaryStoredHistoryOwner { .init(sessionID: "foreign-guidance-chat",
            storedProjectID: owner.storedProjectID, storedDirectory: owner.storedDirectory) }
        let storage: LocalCommandStorageStamp
        let humanID = UUID().uuidString
        let assistantID = UUID().uuidString
        let attempt = UUID()
        let prompt: String
        let response = "Synthetic completed implementation response"
        let userRow: Int64
        let assistantRow: Int64
        let userCreated: Int64
        let assistantCreated: Int64
        let plan: TaskGuidanceLineagePlanEvidence

        init(db: DatabaseManager = .createInMemory(), completed: Bool = true,
             prompt: String = "Implement a Swift API", mode: AgentMode = .build,
             stage: TaskGuidanceStageContext = .init(scope: .existingChange, stage: .implementAtom), verifiedStack: String? = nil) throws {
            self.db = db
            self.prompt = prompt
            sql = try #require(db.db)
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
            let generation = try #require(db.startupReadReceipt)
            storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            try db.insertProject(id: owner.storedProjectID, name: "Synthetic", path: owner.storedDirectory)
            for session in [owner.sessionID, "foreign-guidance-chat"] {
                try db.insertSession(id: session, projectId: owner.storedProjectID, title: session, directory: owner.storedDirectory)
            }
            let info = MessageSendInfo(modelID: "synthetic-fixture", tools: [], sentAt: Date(timeIntervalSince1970: 42))
            let human = Message(id: humanID, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []), sendInfo: info)
            try #require(bridge.saveMessageReportingFailure(human, sessionId: owner.sessionID))
            try sql.run("UPDATE messages SET metadata=json_set(metadata,'$.contextSummary','Synthetic context','$.futureFixture',json(?)) WHERE id=?",
                #"{"retained":31}"#, humanID)
            try db.insertMessage(id: assistantID, sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
            try sql.run("UPDATE messages SET created_at=42 WHERE session_id=?", owner.sessionID)
            let saved = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage)
            let original = try #require(saved.entries.first)
            let answer = try #require(saved.entries.last)
            userRow = original.rowID; assistantRow = answer.rowID
            userCreated = original.createdAtSeconds; assistantCreated = answer.createdAtSeconds
            let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: saved, owner: owner,
                expectedStorage: storage, currentUser: .init(sessionID: owner.sessionID, rowID: humanID, content: .init(prompt)),
                boundary: .persistedCurrentTurn(rawAuthoredText: prompt, assistantID: assistantID,
                    assistantPlaceholderBody: "", knownNotices: []))
            let proof = try #require(prepared.currentAuthoredProof)
            let identity = Wire.Owner(sessionID: owner.sessionID, userID: humanID, assistantID: assistantID, attemptID: attempt)
            let request = Wire.StampedEvent(ordinal: 0, event: .user(.init(prompt)))
            _ = try db.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
                turn: .init(owner: identity, state: .inFlight, events: [request]), owner: owner,
                expectedStorage: storage, authoredProof: proof)
            if completed {
                let result = Wire.StampedEvent(ordinal: 1, event: .assistant(.init(response)))
                _ = try db.checkpointOrdinaryWireHistory(previousRevision: 0, revision: 1,
                    turn: .init(owner: identity, state: .inFlight, events: [request, result]), owner: owner,
                    expectedStorage: storage, authoredProof: proof)
                _ = try db.checkpointOrdinaryWireHistory(previousRevision: 1, revision: 2,
                    turn: .init(owner: identity, state: .completed, events: [request, result]), owner: owner,
                    expectedStorage: storage, authoredProof: proof)
                try #require(bridge.saveOrdinaryWireMessage(.init(id: assistantID, role: .assistant, content: response,
                    isFinished: true), owner: owner, attemptID: attempt, expectedStorage: storage, bodyRevision: 0))
            }
            let taskOwner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
                feedVisit: UUID(), databaseVisit: UUID(), sessionID: Data(owner.sessionID.utf8),
                projectRoot: Data(owner.storedDirectory.utf8), taskID: try #require(UUID(uuidString: humanID)))
            let canonical = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: mode,
                taskOwner: taskOwner, context: stage, verifiedStack: verifiedStack)
            plan = try #require(TaskGuidanceLineagePlanEvidence(plan: canonical))
        }

        func candidate(system: String = "Synthetic actual system bytes", stackEvidenceSHA256: String? = nil) -> TaskGuidanceLineageWriteCandidate {
            .init(plan: plan, originalUserID: humanID, assistantID: assistantID, attemptID: attempt,
                userRowID: userRow, assistantRowID: assistantRow, userCreatedAt: userCreated,
                assistantCreatedAt: assistantCreated, answerSHA256: TaskGuidanceLineagePlanEvidence.digest(response),
                appliedSystemSHA256: TaskGuidanceLineagePlanEvidence.digest(system), stackEvidenceSHA256: stackEvidenceSHA256)
        }

        func appendHuman(_ text: String, owner target: OrdinaryStoredHistoryOwner? = nil) throws -> TaskGuidanceStoredHumanObservation {
            let target = target ?? owner
            let id = UUID().uuidString
            let human = Message(id: id, role: .user, content: text, parts: MessagePartsBuilder.displayParts(text: text, images: []),
                sendInfo: .init(modelID: "synthetic-fixture"))
            try #require(bridge.saveMessageReportingFailure(human, sessionId: target.sessionID))
            return try db.readTaskGuidanceLatestHuman(owner: target, expectedStorage: storage, userID: id, rawAuthoredText: text)
        }
    }
}
