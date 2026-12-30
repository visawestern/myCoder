import Foundation
import SQLite
import MyCoderCore

/// Observed by the original completed, actually-dispatched host callback.
/// The storage writer independently rechecks every source and the ledger.
package struct TaskGuidanceLineageWriteCandidate: Sendable {
    package let plan: TaskGuidanceLineagePlanEvidence
    package let originalUserID: String
    package let assistantID: String
    package let attemptID: UUID
    package let userRowID: Int64
    package let assistantRowID: Int64
    package let userCreatedAt: Int64
    package let assistantCreatedAt: Int64
    package let answerSHA256: String
    package let appliedSystemSHA256: String
    package let stackEvidenceSHA256: String?

    package init(plan: TaskGuidanceLineagePlanEvidence, originalUserID: String, assistantID: String, attemptID: UUID,
                 userRowID: Int64, assistantRowID: Int64, userCreatedAt: Int64, assistantCreatedAt: Int64,
                 answerSHA256: String, appliedSystemSHA256: String, stackEvidenceSHA256: String? = nil) {
        self.plan = plan
        self.originalUserID = originalUserID
        self.assistantID = assistantID
        self.attemptID = attemptID
        self.userRowID = userRowID
        self.assistantRowID = assistantRowID
        self.userCreatedAt = userCreatedAt
        self.assistantCreatedAt = assistantCreatedAt
        self.answerSHA256 = answerSHA256
        self.appliedSystemSHA256 = appliedSystemSHA256
        self.stackEvidenceSHA256 = stackEvidenceSHA256
    }
}

extension DatabaseManager {
    /// - Input: exact original captured owner, storage and completed host lineage candidate.
    /// - Output: one stored lineage observation, or a refusal.
    /// - What: compare exact latest physical pair and completed ledger under one immediate transaction.
    ///   Write only additive metadata on its original human; never write the fenced assistant or history payload.
    /// - Dependencies: lifecycleLock, currentWireLedger, wireOwnedPair and typed MessageSendInfo.
    package func persistOrdinaryTaskGuidanceLineage(owner: OrdinaryStoredHistoryOwner,
                                                   expectedStorage: LocalCommandStorageStamp,
                                                   candidate: TaskGuidanceLineageWriteCandidate) throws -> TaskGuidanceLineageRecord {
        try Task.checkCancellation()
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var saved: TaskGuidanceLineageRecord?
            try connection.transaction(.immediate) {
                try requireLineageStorage(expectedStorage, on: connection)
                let rows = try TaskGuidanceLineageSQL.suffix(owner: owner, count: candidate.plan.previous == nil ? 2 : 4, connection: connection)
                guard rows.count >= 2, let answer = rows.first,
                      let human = rows.dropFirst().first,
                      human.role == "user", answer.role == "assistant",
                      candidate.originalUserID.utf8.elementsEqual(human.id.utf8),
                      candidate.assistantID.utf8.elementsEqual(answer.id.utf8),
                      human.rowID == candidate.userRowID, human.created == candidate.userCreatedAt,
                      answer.rowID == candidate.assistantRowID, answer.created == candidate.assistantCreatedAt,
                      candidate.answerSHA256 == TaskGuidanceLineagePlanEvidence.digest(answer.body),
                      candidate.plan.current,
                      candidate.plan.matchesOriginalRequest(human.body)
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                if candidate.plan.previous != nil {
                    guard rows.count == 4,
                          let prior = try verifiedLineage(owner: owner, human: rows[3], answer: rows[2], connection: connection),
                          prior.isPrevious(of: candidate.plan), prior.stackEvidenceSHA256 == candidate.stackEvidenceSHA256
                    else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                }
                let ledger = try verifyLineagePair(owner: owner, human: human, answer: answer,
                    attemptID: candidate.attemptID, connection: connection)
                guard let record = TaskGuidanceLineageRecord(plan: candidate.plan,
                    sessionID: Data(owner.sessionID.utf8), projectID: Data(owner.storedProjectID.utf8),
                    directory: Data(owner.storedDirectory.utf8), originalUserID: Data(human.id.utf8), assistantID: Data(answer.id.utf8),
                    userRowID: human.rowID, assistantRowID: answer.rowID, userCreatedAt: human.created, assistantCreatedAt: answer.created,
                    attemptID: candidate.attemptID, ledgerIncarnation: ledger.incarnation, ledgerRevision: ledger.revision,
                    bodyRevision: ledger.bodyRevision, authoredHash: ledger.authoredHash,
                    ledgerPayloadHash: try TaskGuidanceLineageSQL.payloadHash(ledger, connection: connection),
                    answerSHA256: candidate.answerSHA256, appliedSystemSHA256: candidate.appliedSystemSHA256,
                    stackEvidenceSHA256: candidate.stackEvidenceSHA256)
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                try Task.checkCancellation()
                try TaskGuidanceLineageSQL.write(record, original: human, owner: owner, connection: connection)
                try requireLineageStorage(expectedStorage, on: connection)
                saved = record
            }
            try requireLineageStorage(expectedStorage, on: connection)
            guard let saved else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return saved
        }
    }

    /// - Input: an independently captured newest exact persisted human row and its original bare continuation.
    /// - Output: previous completed lineage only if the new human and every prior-source witness still agree.
    /// - What: bounded three-row read; no backward task search, synthetic human, stage advancement or routing.
    /// - Dependencies: local storage stamp, verified actual wire ledger and immutable lineage digests.
    package func readOrdinaryTaskGuidanceLineageBeforeHuman(_ newlyAuthored: TaskGuidanceStoredHumanObservation,
                                                           prompt: String) throws -> TaskGuidanceLineageRecord? {
        try Task.checkCancellation()
        guard TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt),
              newlyAuthored.record.role == "user",
              newlyAuthored.record.content.utf8.elementsEqual(prompt.utf8),
              newlyAuthored.parts.count == 1, let textPart = newlyAuthored.parts.first,
              textPart.type == "text", textPart.sequenceOrder == 0,
              UUID(uuidString: newlyAuthored.record.id) != nil else { return nil }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var found: TaskGuidanceLineageRecord?
            var observedStamp: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                try requireLineageStorage(newlyAuthored.storage, on: connection)
                guard let stamp = try PassiveVisualHistorySQL.readStamp(connection) else { return }
                let rows = try TaskGuidanceLineageSQL.suffix(owner: newlyAuthored.owner, count: 3, connection: connection)
                guard rows.count >= 3, let latest = rows.first, let human = rows.dropFirst(2).first,
                      latest.role == "user", latest.id.utf8.elementsEqual(newlyAuthored.record.id.utf8),
                      latest.rowID == newlyAuthored.rowID, latest.created == newlyAuthored.createdAtSeconds,
                      latest.body.utf8.elementsEqual(prompt.utf8),
                      !latest.id.utf8.elementsEqual(human.id.utf8),
                      latest.metadata.map({ Data($0.utf8) }) == newlyAuthored.record.metadata.map({ Data($0.utf8) }),
                      !MessageMetadataCodec.decode(latest.metadata).wasInterrupted,
                      try TaskGuidanceLineageSQL.matchesPlainPart(textPart, row: latest, connection: connection),
                      human.role == "user", rows[1].role == "assistant",
                      let prior = try verifiedLineage(owner: newlyAuthored.owner, human: human, answer: rows[1], connection: connection)
                else { return }
                if prior.plan.previous != nil {
                    let extended = try TaskGuidanceLineageSQL.suffix(owner: newlyAuthored.owner, count: 5, connection: connection)
                    guard extended.count == 5,
                          let ancestor = try verifiedLineage(owner: newlyAuthored.owner, human: extended[4], answer: extended[3], connection: connection),
                          ancestor.isPrevious(of: prior.plan), ancestor.stackEvidenceSHA256 == prior.stackEvidenceSHA256 else { return }
                }
                try requireLineageStorage(newlyAuthored.storage, on: connection)
                guard try PassiveVisualHistorySQL.readStamp(connection) == stamp else { return }
                observedStamp = stamp
                found = prior
            }
            try requireLineageStorage(newlyAuthored.storage, on: connection)
            try Task.checkCancellation()
            if found != nil {
                guard let observedStamp, try PassiveVisualHistorySQL.readStamp(connection) == observedStamp
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
            }
            return found
        }
    }

    /// - Input: already observed adjacent predecessor and captured owner.
    /// - Output: original exact root human request for existing legacy task classification only.
    /// - What: independently reobserve the logical root's immutable record and physical ledger; no history scan.
    /// - Dependencies: indexed exact root ID, canonical link digest and local storage stamp.
    package func ordinaryTaskGuidanceRootRequest(owner: OrdinaryStoredHistoryOwner,
        expectedStorage: LocalCommandStorageStamp, prior: TaskGuidanceLineageRecord) throws -> String? {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: String?
            var observedStamp: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                try requireLineageStorage(expectedStorage, on: connection)
                guard let stamp = try PassiveVisualHistorySQL.readStamp(connection),
                      let prompt = try verifiedRootRequest(owner: owner, prior: prior, connection: connection),
                      try PassiveVisualHistorySQL.readStamp(connection) == stamp else { return }
                observedStamp = stamp
                result = prompt
            }
            try requireLineageStorage(expectedStorage, on: connection)
            if result != nil {
                guard let observedStamp, try PassiveVisualHistorySQL.readStamp(connection) == observedStamp
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
            }
            return result
        }
    }

    /// - Input: current admitted human/shell and previously observed completed lineage.
    /// - Output: true only while that exact adjacent completed pair remains valid.
    /// - What: reobserve before ordinary dispatch; never replace a missing predecessor.
    /// - Dependencies: bounded suffix, physical completed attempt and exact lineage digests.
    package func matchesOrdinaryTaskGuidancePredecessor(owner: OrdinaryStoredHistoryOwner,
        expectedStorage: LocalCommandStorageStamp, userID: String, assistantID: String,
        prompt: String, expected: TaskGuidanceLineageRecord,
        authored: TaskGuidanceStoredHumanObservation) throws -> Bool {
        guard TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt),
              authored.owner == owner, authored.storage == expectedStorage,
              authored.record.id.utf8.elementsEqual(userID.utf8), authored.record.content.utf8.elementsEqual(prompt.utf8),
              authored.parts.count == 1, let part = authored.parts.first else { return false }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var matches = false
            var observedStamp: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                try requireLineageStorage(expectedStorage, on: connection)
                guard let stamp = try PassiveVisualHistorySQL.readStamp(connection) else { return }
                let rows = try TaskGuidanceLineageSQL.suffix(owner: owner, count: 4, connection: connection)
                guard rows.count == 4, rows[0].role == "assistant", !rows[0].finished,
                      rows[0].id.utf8.elementsEqual(assistantID.utf8), rows[1].role == "user",
                      rows[1].id.utf8.elementsEqual(userID.utf8), rows[1].body.utf8.elementsEqual(prompt.utf8),
                      rows[1].rowID == authored.rowID, rows[1].created == authored.createdAtSeconds,
                      try TaskGuidanceLineageSQL.matchesPlainPart(part, row: rows[1], connection: connection),
                      let observed = try verifiedLineage(owner: owner, human: rows[3], answer: rows[2], connection: connection),
                      observed == expected, try verifiedRootRequest(owner: owner, prior: observed, connection: connection) != nil,
                      try PassiveVisualHistorySQL.readStamp(connection) == stamp
                else { return }
                try requireLineageStorage(expectedStorage, on: connection)
                observedStamp = stamp
                matches = true
            }
            try requireLineageStorage(expectedStorage, on: connection)
            if matches {
                guard let observedStamp, try PassiveVisualHistorySQL.readStamp(connection) == observedStamp
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
            }
            return matches
        }
    }

    /// - Input: exact previously retained local lineage and same connection.
    /// - Output: original unchanged logical root's text or nil; never a new user message.
    /// - What: check the root record's canonical digest and physical completed pair.
    /// - Dependencies: exact current owner and typed root witness.
    private func verifiedRootRequest(owner: OrdinaryStoredHistoryOwner, prior: TaskGuidanceLineageRecord,
        connection: Connection) throws -> String? {
        let rootID = prior.plan.rootTaskID.uuidString
        guard let root = try TaskGuidanceLineageSQL.row(owner: owner, id: rootID, connection: connection),
              let record = MessageMetadataCodec.decode(root.metadata).sendInfo?.taskGuidanceLineage,
              record.plan.previous == nil, record.plan.taskID == prior.plan.rootTaskID,
              let rootDigest = record.identitySHA256,
              rootDigest == (prior.plan.previous?.rootRecordSHA256 ?? prior.identitySHA256),
              let assistant = String(data: record.assistantID, encoding: .utf8),
              let answer = try TaskGuidanceLineageSQL.row(owner: owner, id: assistant, connection: connection),
              try verifiedLineage(owner: owner, human: root, answer: answer, connection: connection) == record
        else { return nil }
        return root.body
    }

    /// - Input: one adjacent original pair on the captured stored owner.
    /// - Output: verified persisted lineage with exact current ledger or nil.
    /// - What: independently rederive each selected plan and all row/attempt data.
    /// - Dependencies: same physical local storage and immutable typed record.
    private func verifiedLineage(owner: OrdinaryStoredHistoryOwner, human: TaskGuidanceLineageSQL.Row,
        answer: TaskGuidanceLineageSQL.Row, connection: Connection) throws -> TaskGuidanceLineageRecord? {
        guard human.role == "user", answer.role == "assistant",
              let prior = MessageMetadataCodec.decode(human.metadata).sendInfo?.taskGuidanceLineage,
              prior.current, prior.sessionID == Data(owner.sessionID.utf8),
              prior.projectID == Data(owner.storedProjectID.utf8), prior.directory == Data(owner.storedDirectory.utf8),
              prior.originalUserID == Data(human.id.utf8), prior.assistantID == Data(answer.id.utf8),
              prior.userRowID == human.rowID, prior.assistantRowID == answer.rowID,
              prior.userCreatedAt == human.created, prior.assistantCreatedAt == answer.created,
              prior.plan.matchesOriginalRequest(human.body), prior.answerSHA256 == TaskGuidanceLineagePlanEvidence.digest(answer.body)
        else { return nil }
        let ledger = try verifyLineagePair(owner: owner, human: human, answer: answer,
                                          attemptID: prior.attemptID, connection: connection)
        guard prior.ledgerIncarnation == ledger.incarnation, prior.ledgerRevision == ledger.revision,
              prior.bodyRevision == ledger.bodyRevision, prior.authoredHash == ledger.authoredHash,
              prior.ledgerPayloadHash == (try TaskGuidanceLineageSQL.payloadHash(ledger, connection: connection))
        else { return nil }
        return prior
    }

    /// - Input: expected stored generation/schema and current transaction.
    /// - Output: no value or explicit stale storage refusal.
    /// - What: never reuse a deleted/reset/reopened database handle.
    /// - Dependencies: exact local storage stamp.
    private func requireLineageStorage(_ expected: LocalCommandStorageStamp, on connection: Connection) throws {
        guard localCommandStorageStamp(on: connection, expectedGeneration: expected.generation) == expected
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
    }

    /// - Input: preceding exact pair and original attempt within a single SQL transaction.
    /// - Output: actual completed current ledger, never a prepared/interrupted or retired attempt.
    /// - What: revalidate its complete authored hash and immutable row ownership against raw storage.
    /// - Dependencies: existing ordinary wire validators.
    private func verifyLineagePair(owner: OrdinaryStoredHistoryOwner, human: TaskGuidanceLineageSQL.Row,
                                   answer: TaskGuidanceLineageSQL.Row, attemptID: UUID,
                                   connection: Connection) throws -> OrdinaryRecordedWireLedger {
        guard try TaskGuidanceLineageSQL.boundedOriginalSources(human: human, answer: answer,
            attemptID: attemptID, connection: connection) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let pair = try wireOwnedPair(connection, owner: owner, userID: human.id, assistantID: answer.id)
        guard let ledger = try currentWireLedger(connection, assistantID: answer.id), ledger.storedOwner == owner,
              ledger.isCurrent, ledger.turn.state == .completed, ledger.turn.owner.attemptID == attemptID,
              ledger.turn.owner.userID.utf8.elementsEqual(human.id.utf8),
              ledger.turn.owner.assistantID.utf8.elementsEqual(answer.id.utf8),
              pair.authoredHash == ledger.authoredHash,
              pair.authoredBody.utf8.elementsEqual(human.body.utf8),
              pair.userRowID == human.rowID, pair.assistantRowID == answer.rowID,
              ledger.userRowID == human.rowID, ledger.assistantRowID == answer.rowID,
              ledger.bodyRevision >= 0, pair.finished, answer.finished,
              !MessageMetadataCodec.decode(human.metadata).wasInterrupted,
              !MessageMetadataCodec.decode(answer.metadata).wasInterrupted
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return ledger
    }
}
