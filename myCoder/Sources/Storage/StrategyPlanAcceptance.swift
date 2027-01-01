import Foundation
import CryptoKit
import SQLite
import MyCoderCore

/// Opaque receipt minted before an independent strategy comparison.
package struct StrategyPlanBaseReceipt: Sendable {
    fileprivate let owner: ExpectedTaskChildOwner
    fileprivate let taskRow: Int64
    fileprivate let originalConsent: OriginalStrategyReplanTaskWitness?
    fileprivate let prefix: String
    fileprivate let stableID: String
    fileprivate let fingerprint: Data
    package let revisionID: String
    package let version: Int64
    package let reviewContext: StrategyPlanReviewContext?
}

/// One durable, reviewed-data proposal; only the fresh exact authored
/// confirmation can accept it. Its creation never updates the active plan.
package struct StrategyPlanProposalReceipt: Sendable {
    fileprivate let base: StrategyPlanBaseReceipt
    fileprivate let proposalRow: Int64
    fileprivate let payload: String
    fileprivate let taskDigest: Data
    fileprivate let worker: ExpectedTaskChildTerminalReceipt
    fileprivate let verifier: ExpectedTaskChildTerminalReceipt
    fileprivate let workerText: String
    fileprivate let verifierText: String
    fileprivate let workerID: String
    fileprivate let verifierID: String
    fileprivate let approvalFloor: Int64
    package let id: String
    package let change: StrategyPlanChange
    package let confirmationText: String
    package let verifiedCandidateDigest: String?
}

extension DatabaseManager {
    /// - Input: original registered saved chat/task owner before research.
    /// - Output: bounded opaque latest plan receipt on the already prepared namespace.
    /// - What: no schema creation, live-selected project adoption or plan mutation.
    /// - Dependencies: exact parent/task, composer witness, existing spec graph.
    package func captureStrategyPlanBase(owner: ExpectedTaskChildOwner, task: ExpectedTask,
        originalConsent: OriginalStrategyReplanTaskWitness? = nil) throws -> StrategyPlanBaseReceipt {
        try lifecycleLock.withLock {
            guard let c = db else { throw StrategyPlanError.stale }
            var result: StrategyPlanBaseReceipt?
            try c.transaction(.deferred) {
                guard [.pending, .assessing, .deferred, .runningParallel].contains(task.status),
                      task.id == owner.taskID, task.sessionID.utf8.elementsEqual(owner.scope.owner.sessionID.utf8),
                      try matchesExpectedTaskCASImage(task, on: c)
                else { throw StrategyPlanError.stale }
                let root = owner.scope.owner.storedDirectory
                let p = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
                let stable = try strategyPlanOwner(owner, phase: task.status, prefix: p, on: c)
                let row = try strategyTaskRow(owner, on: c)
                if let originalConsent {
                    guard task.status == .runningParallel,
                          try matchesOriginalStrategyReplanWitness(originalConsent, owner: owner, taskRow: row,
                            phase: .runningParallel, on: c)
                    else { throw StrategyPlanError.notConfirmed }
                }
                let graph = try StrategyPlanGraph.load(c, prefix: p, root: root)
                let version = try StrategyPlanGraph.integer(graph.revision, 3)
                guard version > 0, version < Int64.max else { throw StrategyPlanError.invalidGraph }
                let review: StrategyPlanReviewContext?
                do { review = try graph.reviewContext() }
                catch { review = nil } // Unsupported graphs still permit independent comparison evidence.
                result = .init(owner: owner, taskRow: row, originalConsent: originalConsent, prefix: p, stableID: stable,
                    fingerprint: try graph.fingerprint(), revisionID: try StrategyPlanGraph.text(graph.revision, 1),
                    version: version, reviewContext: review)
            }
            guard let result else { throw StrategyPlanError.stale }
            return result
        }
    }

    /// - Input: captured pre-search base and exact post-commit parent/child receipts.
    /// - Output: true only for independent exact current evidence; no proposal/plan write.
    /// - What: read-only handoff before a host may present a typed plan review.
    /// - Dependencies: same coherent transaction, original base and terminal receipts.
    package func isStrategyPlanEvidenceCurrent(base: StrategyPlanBaseReceipt, task: ExpectedTask,
        worker: ExpectedTaskChildTerminalReceipt, verifier: ExpectedTaskChildTerminalReceipt,
        workerText: String, verifierText: String) throws -> Bool {
        try lifecycleLock.withLock {
            guard let c = db else { return false }
            var current = false
            try c.transaction(.deferred) {
                guard task.status == .done, task.id == base.owner.taskID,
                      try matchesExpectedTaskCASImage(task, on: c),
                      let workerID = task.childSessionID, let verifierID = task.verifySessionID,
                      try validateStrategyTerminalPair(base.owner, taskRow: base.taskRow,
                        worker: worker, verifier: verifier, workerID: workerID, verifierID: verifierID,
                        workerText: workerText, verifierText: verifierText, on: c)
                else { return }
                _ = try strategyBaseCurrent(base, requireLatest: true, on: c)
                current = true
            }
            return current
        }
    }

    /// - Input: exact pre-search base and actual checked terminal pair after parent commit.
    /// - Output: one durable idempotent evidence-only history event.
    /// - What: records provenance/digests, never stores raw report as authority or changes the plan.
    /// - Dependencies: same immediate transaction and exact source/base readback.
    package func recordVerifiedStrategyPlanEvidence(base: StrategyPlanBaseReceipt, task: ExpectedTask,
        worker: ExpectedTaskChildTerminalReceipt, verifier: ExpectedTaskChildTerminalReceipt,
        workerText: String, verifierText: String) throws -> StrategyPlanEvidenceReceipt {
        try lifecycleLock.withLock {
            guard let c = db else { throw StrategyPlanError.stale }
            var result: StrategyPlanEvidenceReceipt?
            try c.transaction(.immediate) {
                guard task.status == .done, task.id == base.owner.taskID,
                      try matchesExpectedTaskCASImage(task, on: c),
                      let workerID = task.childSessionID, let verifierID = task.verifySessionID,
                      try validateStrategyTerminalPair(base.owner, taskRow: base.taskRow,
                        worker: worker, verifier: verifier, workerID: workerID, verifierID: verifierID,
                        workerText: workerText, verifierText: verifierText, on: c)
                else { throw StrategyPlanError.unverified }
                _ = try strategyBaseCurrent(base, requireLatest: true, on: c)
                let taskDigest = try strategyTaskDigest(base.owner, on: c)
                let payload = String(decoding: try StrategyPlanHistory.json(StrategyEvidenceRecord(baseRevisionID: base.revisionID,
                    baseDigest: base.fingerprint, taskID: task.id.uuidString, taskDigest: taskDigest,
                    workerID: workerID, verifierID: verifierID,
                    workerDigest: Data(SHA256.hash(data: Data(workerText.utf8))),
                    verifierDigest: Data(SHA256.hash(data: Data(verifierText.utf8))))), as: UTF8.self)
                let id = "strategy-evidence-" + task.id.uuidString
                let root = base.owner.scope.owner.storedDirectory
                let previous = try StrategyPlanHistory.read(id: id, prefix: base.prefix, on: c)
                if let previous {
                    guard try StrategyPlanGraph.text(previous, 2).utf8.elementsEqual(root.utf8),
                          try StrategyPlanGraph.text(previous, 3) == "spec_revision",
                          try StrategyPlanGraph.text(previous, 4).utf8.elementsEqual(base.revisionID.utf8),
                          try StrategyPlanGraph.text(previous, 5) == "strategy_evidence_verified",
                          try StrategyPlanGraph.text(previous, 6).utf8.elementsEqual(payload.utf8),
                          try StrategyPlanGraph.text(previous, 7) == "orchestrator"
                    else { throw StrategyPlanError.stale }
                } else {
                    _ = try StrategyPlanHistory.append(id: id, root: root, entity: base.revisionID,
                        action: "strategy_evidence_verified", actor: "orchestrator",
                        payload: payload, prefix: base.prefix, on: c)
                }
                guard try strategyTaskDigest(base.owner, on: c) == taskDigest,
                      try validateStrategyTerminalPair(base.owner, taskRow: base.taskRow,
                        worker: worker, verifier: verifier, workerID: workerID, verifierID: verifierID,
                        workerText: workerText, verifierText: verifierText, on: c)
                else { throw StrategyPlanError.stale }
                _ = try strategyBaseCurrent(base, requireLatest: true, on: c)
                result = .init(id: id, baseRevisionID: base.revisionID, alreadyCommitted: previous != nil)
            }
            guard let result else { throw StrategyPlanError.stale }
            return result
        }
    }

    /// - Input: captured original base and an inert typed worker candidate before independent verification.
    /// - Output: no value or a stale/invalid graph error; no proposal or revision write.
    /// - What: reject graph aliases, cycles, changed original requirements or non-current parent before verifier dispatch.
    /// - Dependencies: original verifying phase, exact base snapshot and bounded DAG validation.
    package func validateStrategyPlanChangeForReview(base: StrategyPlanBaseReceipt, change: StrategyPlanChange) throws {
        try lifecycleLock.withLock {
            guard let c = db, base.reviewContext != nil else { throw StrategyPlanError.stale }
            try c.transaction(.deferred) {
                let graph = try strategyBaseCurrent(base, requireLatest: true, phase: .verifying, on: c)
                _ = try graph.order(change)
            }
        }
    }

    /// - Input: retained base, actual terminal task, distinct checked worker and verifier, typed candidate.
    /// - Output: durable opaque review/proposal receipt; no accepted revision or execution.
    /// - What: require exact nonstitched terminal reply proof and strict independent PASS; never parse report prose.
    /// - Dependencies: same-transaction owner, source receipts and immutable graph.
    package func recordStrategyPlanProposal(base: StrategyPlanBaseReceipt, task: ExpectedTask,
        worker: ExpectedTaskChildTerminalReceipt, verifier: ExpectedTaskChildTerminalReceipt,
        workerText: String, verifierText: String, change: StrategyPlanChange,
        verifiedCandidateDigest: String? = nil) throws -> StrategyPlanProposalReceipt {
        try lifecycleLock.withLock {
            guard let c = db else { throw StrategyPlanError.stale }
            var result: StrategyPlanProposalReceipt?
            try c.transaction(.immediate) {
                guard task.status == .done, task.id == base.owner.taskID,
                      try matchesExpectedTaskCASImage(task, on: c),
                      let workerID = task.childSessionID, let verifierID = task.verifySessionID,
                      !workerID.utf8.elementsEqual(verifierID.utf8),
                      try validateStrategyTerminalPair(base.owner, taskRow: base.taskRow,
                        worker: worker, verifier: verifier, workerID: workerID, verifierID: verifierID,
                        workerText: workerText, verifierText: verifierText, on: c)
                else { throw StrategyPlanError.unverified }
                let graph = try strategyBaseCurrent(base, requireLatest: true, on: c)
                _ = try graph.order(change)
                if let verifiedCandidateDigest {
                    guard try StrategyPlanCandidateProof.digest(change) == verifiedCandidateDigest,
                          StrategyPlanCandidateProof.accepts(verifierText, digest: verifiedCandidateDigest)
                    else { throw StrategyPlanError.unverified }
                }
                let taskDigest = try strategyTaskDigest(base.owner, on: c)
                let session = base.owner.scope.owner.sessionID
                let floor = try c.scalar("SELECT COALESCE(MAX(rowid),0) FROM main.messages WHERE session_id=? COLLATE BINARY", session) as? Int64
                guard let floor, floor >= 0 else { throw StrategyPlanError.stale }
                let id = UUID().uuidString
                let presentationOwner = try strategyPlanPresentationOwner(base.owner.scope, prefix: base.prefix, on: c)
                guard presentationOwner.namespaceStableID.utf8.elementsEqual(base.stableID.utf8)
                else { throw StrategyPlanError.stale }
                let workerIncarnation = try strategyPlanPresentationChildIncarnation(workerID, owner: base.owner.scope.owner, on: c)
                let verifierIncarnation = try strategyPlanPresentationChildIncarnation(verifierID, owner: base.owner.scope.owner, on: c)
                let data = try StrategyPlanHistory.json(StrategyProposalRecord(baseRevisionID: base.revisionID,
                    baseVersion: base.version, baseDigest: base.fingerprint, presentationOwner: presentationOwner,
                    taskID: task.id.uuidString, taskDigest: taskDigest,
                    workerID: workerID, verifierID: verifierID, workerIncarnation: workerIncarnation,
                    verifierIncarnation: verifierIncarnation, change: change, approvalFloor: floor,
                    verifiedCandidateDigest: verifiedCandidateDigest))
                let payload = String(decoding: data, as: UTF8.self)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let confirmation = "Confirm strategy plan \(id) base \(base.revisionID) SHA256 \(digest)"
                let root = base.owner.scope.owner.storedDirectory
                let row = try StrategyPlanHistory.append(id: id, root: root, entity: base.revisionID, action: "strategy_plan_proposed",
                    actor: "orchestrator", payload: payload, prefix: base.prefix, on: c)
                let receipt = StrategyPlanProposalReceipt(base: base, proposalRow: row, payload: payload,
                    taskDigest: taskDigest, worker: worker, verifier: verifier, workerText: workerText,
                    verifierText: verifierText, workerID: workerID, verifierID: verifierID, approvalFloor: floor,
                    id: id, change: change, confirmationText: confirmation, verifiedCandidateDigest: verifiedCandidateDigest)
                try requireStrategyProposal(receipt, on: c)
                _ = try strategyBaseCurrent(base, requireLatest: true, on: c)
                result = receipt
            }
            guard let result else { throw StrategyPlanError.stale }
            return result
        }
    }

    /// - Input: exact retained proposal and an actually authored later confirmation row.
    /// - Output: one appended graph-complete revision, or its exact idempotent receipt.
    /// - What: no automatic application from an objection, model PASS, stale base or unconfirmed proposal.
    /// - Dependencies: same immediate transaction, complete old/new graph proofs and durable history receipt.
    package func commitStrategyPlanAcceptance(proposal: StrategyPlanProposalReceipt,
        confirmationHumanID: String) throws -> StrategyPlanAcceptanceReceipt {
        try commitStrategyPlanAcceptance(proposal: proposal, authority: .laterHuman(confirmationHumanID))
    }

    /// - Input: retained typed verified proposal with original before-search genuine-human command capture.
    /// - Output: append-only exact accepted revision, or refusal without change.
    /// - What: no second confirmation for the authorized direct revision request; no raw model/user-role text grant.
    /// - Dependencies: bound original task receipt, independent typed digest and existing transactional acceptance.
    package func commitOriginalStrategyPlanAcceptance(proposal: StrategyPlanProposalReceipt) throws -> StrategyPlanAcceptanceReceipt {
        try commitStrategyPlanAcceptance(proposal: proposal, authority: .originalTask)
    }

    /// - Input: exact proposal and host-selected consent source.
    /// - Output: one committed graph-complete reviewed revision, or an exact idempotent receipt.
    /// - What: require the same original authority and terminal pair before and after write.
    /// - Dependencies: same immediate transaction and original plan fingerprint.
    private func commitStrategyPlanAcceptance(proposal: StrategyPlanProposalReceipt,
        authority: StrategyAcceptanceAuthority) throws -> StrategyPlanAcceptanceReceipt {
        try lifecycleLock.withLock {
            guard let c = db else { throw StrategyPlanError.stale }
            var result: StrategyPlanAcceptanceReceipt?
            try c.transaction(.immediate) {
                try requireStrategyProposal(proposal, on: c)
                let proof = try strategyAcceptanceProof(proposal, authority: authority, on: c)
                let base = proposal.base, root = base.owner.scope.owner.storedDirectory
                let acceptanceID = "strategy-accepted-" + proposal.id
                if let stored = try StrategyPlanHistory.read(id: acceptanceID, prefix: base.prefix, on: c) {
                    result = try replayStrategyAcceptance(stored, proposal: proposal, proof: proof, on: c)
                    return
                }
                let old = try strategyBaseCurrent(base, requireLatest: true, on: c)
                let now = Int64(Date().timeIntervalSince1970)
                let newID = UUID().uuidString, version = base.version + 1
                let p = base.prefix
                let newDigest = try old.appendAcceptedClone(change: proposal.change, root: root,
                    prefix: p, revisionID: newID, version: version, baseRevisionID: base.revisionID, now: now, on: c)
                let payload = String(decoding: try StrategyPlanHistory.json(StrategyAcceptanceRecord(proposalID: proposal.id,
                    humanID: proof.id, humanRow: proof.row, authorizationKind: proof.kind,
                    revisionID: newID, graphDigest: newDigest)), as: UTF8.self)
                _ = try StrategyPlanHistory.append(id: acceptanceID, root: root, entity: newID, action: "strategy_plan_accepted",
                    actor: "user", payload: payload, prefix: p, on: c)
                try requireStrategyProposal(proposal, on: c)
                guard try strategyAcceptanceProof(proposal, authority: authority, on: c) == proof,
                      try StrategyPlanGraph.load(c, prefix: p, root: root).fingerprint() == newDigest
                else { throw StrategyPlanError.stale }
                _ = try strategyBaseCurrent(base, requireLatest: false, on: c)
                result = .init(proposalID: proposal.id, revisionID: newID, version: version, alreadyCommitted: false)
            }
            guard let result else { throw StrategyPlanError.stale }
            return result
        }
    }

    /// - Input: original physical owner, exact expected task phase and same namespace.
    /// - Output: preserved namespace stable ID or refusal.
    /// - What: no path-only fallback, absent/foreign/recreated project, or rotated route.
    /// - Dependencies: composer witness and existing registry.
    private func strategyPlanOwner(_ owner: ExpectedTaskChildOwner, phase: ExpectedTask.Status,
        prefix: String, on c: Connection) throws -> String {
        let root = owner.scope.owner.storedDirectory
        guard !Task.isCancelled, root.hasPrefix("/"), root != "/",
              owner.scope.owner.storedProjectID.utf8.elementsEqual(root.utf8),
              prefix.utf8.elementsEqual(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root).utf8),
              localCommandStorageStamp(on: c, expectedGeneration: owner.scope.storage.generation) == owner.scope.storage,
              try matchesComposerLaunchStorage(owner.persisted, owner: owner.scope.owner, on: c),
              try readExpectedTaskOwnerRoute(c, owner: owner.scope.owner, taskID: owner.taskID,
                  authoredText: owner.authoredText, status: phase) == owner.route,
              let stableBlob = try c.scalar("SELECT CAST(value AS BLOB) FROM \(prefix)_project_metadata WHERE key='stable_id' COLLATE BINARY AND typeof(value)='text'") as? Blob,
              let stable = StrategyPlanGraph.decodedText(stableBlob, maximum: 4_096), !stable.isEmpty
        else { throw StrategyPlanError.stale }
        return stable
    }

    /// - Input: retained original base and whether it must remain latest.
    /// - Output: same exact existing graph only.
    /// - What: after a legitimate append, still verify the original immutable rows.
    /// - Dependencies: current owner and fingerprints.
    private func strategyBaseCurrent(_ base: StrategyPlanBaseReceipt, requireLatest: Bool,
        phase: ExpectedTask.Status = .done, on c: Connection) throws -> StrategyPlanGraph {
        let stable = try strategyPlanOwner(base.owner, phase: phase, prefix: base.prefix, on: c)
        guard stable.utf8.elementsEqual(base.stableID.utf8), try strategyTaskRow(base.owner, on: c) == base.taskRow
        else { throw StrategyPlanError.stale }
        let root = base.owner.scope.owner.storedDirectory
        let graph = try StrategyPlanGraph.load(c, prefix: base.prefix, root: root,
            revisionID: requireLatest ? nil : base.revisionID,
            expectedLatestRevisionID: requireLatest ? base.revisionID : nil)
        guard try StrategyPlanGraph.text(graph.revision, 1).utf8.elementsEqual(base.revisionID.utf8),
              try graph.fingerprint() == base.fingerprint else { throw StrategyPlanError.stale }
        return graph
    }

    /// - Input: retained expected-task owner.
    /// - Output: same exact physical parent-task row.
    /// - What: match authored bytes and creation, never reuse foreign ID.
    /// - Dependencies: SQLite BINARY and rowid.
    private func strategyTaskRow(_ owner: ExpectedTaskChildOwner, on c: Connection) throws -> Int64 {
        let row = try StrategyPlanGraph.rows(c, """
            SELECT rowid FROM expected_tasks WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY
              AND text=? COLLATE BINARY AND created_at=? LIMIT 2
            """, [owner.taskID.uuidString, owner.scope.owner.sessionID, owner.authoredText, owner.createdAtSeconds],
            types: "i", limit: 1)
        guard let first = row.first else { throw StrategyPlanError.stale }
        return try StrategyPlanGraph.integer(first, 0)
    }

    /// - Input: original exact parent/task owner after independent verification.
    /// - Output: full task physical record digest.
    /// - What: revoke proposal on same-ID record rewrite, not only changed status.
    /// - Dependencies: exact rows and digest.
    private func strategyTaskDigest(_ owner: ExpectedTaskChildOwner, on c: Connection) throws -> Data {
        let rows = try Self.strategyPlanPresentationTaskRows(taskID: owner.taskID.uuidString,
            sessionID: owner.scope.owner.sessionID, on: c)
        guard rows.count == 1 else { throw StrategyPlanError.stale }
        return try StrategyPlanGraph.digest([rows])
    }

    /// - Input: one retained durable proposal and same original transaction.
    /// - Output: exact proposal, original task and independent child proof, or refusal.
    /// - What: neither raw report text nor another window's task supplies authorization.
    /// - Dependencies: immutable history row and checked terminal pair.
    private func requireStrategyProposal(_ proposal: StrategyPlanProposalReceipt, on c: Connection) throws {
        let base = proposal.base
        guard try strategyTaskDigest(base.owner, on: c) == proposal.taskDigest,
              try validateStrategyTerminalPair(base.owner, taskRow: base.taskRow,
                worker: proposal.worker, verifier: proposal.verifier, workerID: proposal.workerID, verifierID: proposal.verifierID,
                workerText: proposal.workerText, verifierText: proposal.verifierText, on: c),
              let row = try StrategyPlanHistory.read(id: proposal.id, prefix: base.prefix, on: c),
              try StrategyPlanGraph.integer(row, 0) == proposal.proposalRow,
              try StrategyPlanGraph.text(row, 2).utf8.elementsEqual(base.owner.scope.owner.storedDirectory.utf8),
              try StrategyPlanGraph.text(row, 4).utf8.elementsEqual(base.revisionID.utf8),
              try StrategyPlanGraph.text(row, 3) == "spec_revision", try StrategyPlanGraph.text(row, 5) == "strategy_plan_proposed",
              try StrategyPlanGraph.text(row, 6).utf8.elementsEqual(proposal.payload.utf8),
              try StrategyPlanGraph.text(row, 7) == "orchestrator"
        else { throw StrategyPlanError.stale }
    }

    /// - Input: retained proposal and exact later response or original genuine-human authority kind.
    /// - Output: the source's durable identity, never a synthetic user message.
    /// - What: typed independently reviewed candidate and original persisted task remain bound through terminal CAS.
    /// - Dependencies: original base receipt and separate later-human proof.
    private func strategyAcceptanceProof(_ proposal: StrategyPlanProposalReceipt,
        authority: StrategyAcceptanceAuthority, on c: Connection) throws -> StrategyAcceptanceProof {
        switch authority {
        case .laterHuman(let id):
            return .init(id: id, row: try strategyConfirmation(proposal, id: id, on: c), kind: nil)
        case .originalTask:
            let base = proposal.base
            guard let original = base.originalConsent, let digest = proposal.verifiedCandidateDigest,
                  try StrategyPlanCandidateProof.digest(proposal.change) == digest,
                  StrategyPlanCandidateProof.accepts(proposal.verifierText, digest: digest),
                  try matchesOriginalStrategyReplanWitness(original, owner: base.owner,
                    taskRow: base.taskRow, phase: .done, on: c)
            else { throw StrategyPlanError.notConfirmed }
            return .init(id: base.owner.taskID.uuidString, row: base.taskRow, kind: "original_expected_task")
        }
    }

    /// - Input: proposal and actual later authored row ID.
    /// - Output: exact current latest human confirmation rowid.
    /// - What: old, foreign, assistant-authored, altered or missing confirmation is not consent.
    /// - Dependencies: original saved parent and exact command bytes.
    private func strategyConfirmation(_ proposal: StrategyPlanProposalReceipt, id: String, on c: Connection) throws -> Int64 {
        let rows = try StrategyPlanGraph.rows(c, """
            SELECT \(try StrategyPlanGraph.exactProjection("rowid,id,session_id,role,content,is_finished,is_streaming", types: "issssii")) FROM main.messages
             WHERE session_id=? COLLATE BINARY AND role='user' COLLATE BINARY
             ORDER BY created_at DESC,rowid DESC LIMIT 1
            """, [proposal.base.owner.scope.owner.sessionID], types: "issssii", limit: 1)
        guard let row = rows.first, try StrategyPlanGraph.text(row, 1).utf8.elementsEqual(id.utf8),
              try StrategyPlanGraph.text(row, 4).utf8.elementsEqual(proposal.confirmationText.utf8),
              try StrategyPlanGraph.integer(row, 5) == 1, try StrategyPlanGraph.integer(row, 6) == 0,
              try StrategyPlanGraph.integer(row, 0) > proposal.approvalFloor
        else { throw StrategyPlanError.notConfirmed }
        return try StrategyPlanGraph.integer(row, 0)
    }

    /// - Input: deterministic accepted history row and same exact confirmation.
    /// - Output: idempotent receipt only for an intact current accepted plan.
    /// - What: lost acknowledgement never appends a second revision.
    /// - Dependencies: accepted payload, old graph and actual promoted graph fingerprint.
    private func replayStrategyAcceptance(_ row: StrategyPlanGraph.Row, proposal: StrategyPlanProposalReceipt,
        proof: StrategyAcceptanceProof, on c: Connection) throws -> StrategyPlanAcceptanceReceipt {
        guard try StrategyPlanGraph.text(row, 3) == "spec_revision", try StrategyPlanGraph.text(row, 5) == "strategy_plan_accepted",
              try StrategyPlanGraph.text(row, 7) == "user",
              try StrategyPlanGraph.text(row, 2).utf8.elementsEqual(proposal.base.owner.scope.owner.storedDirectory.utf8)
        else { throw StrategyPlanError.stale }
        let data = Data(try StrategyPlanGraph.text(row, 6).utf8)
        let record = try JSONDecoder().decode(StrategyAcceptanceRecord.self, from: data)
        guard record.proposalID == proposal.id, record.humanID.utf8.elementsEqual(proof.id.utf8),
              record.humanRow == proof.row, record.authorizationKind == proof.kind,
              try StrategyPlanGraph.text(row, 4) == record.revisionID
        else { throw StrategyPlanError.notConfirmed }
        let base = proposal.base
        _ = try strategyBaseCurrent(base, requireLatest: false, on: c)
        let graph = try StrategyPlanGraph.load(c, prefix: base.prefix, root: base.owner.scope.owner.storedDirectory)
        guard try StrategyPlanGraph.text(graph.revision, 1) == record.revisionID,
              try graph.fingerprint() == record.graphDigest,
              try StrategyPlanGraph.integer(graph.revision, 3) == base.version + 1
        else { throw StrategyPlanError.stale }
        return .init(proposalID: proposal.id, revisionID: record.revisionID, version: base.version + 1, alreadyCommitted: true)
    }

}
