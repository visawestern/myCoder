import Foundation
import CryptoKit
import SQLite
import MyCoderCore

/// Original expected-task owner. This remains valid across visible chat switches, never across a storage/route replacement.
package struct ExpectedTaskChildOwner: Sendable {
    package let scope: OrdinaryStoredHistoryScope
    package let persisted: ComposerLaunchStorageWitness
    package let taskID: UUID
    package let authoredText: String
    package let createdAtSeconds: Int64
    package let route: ExpectedTaskOwnerRoute

    package init(scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness,
                 taskID: UUID, authoredText: String, createdAtSeconds: Int64, route: ExpectedTaskOwnerRoute) {
        self.scope = scope
        self.persisted = persisted
        self.taskID = taskID
        self.authoredText = authoredText
        self.createdAtSeconds = createdAtSeconds
        self.route = route
    }
}

/// Checked child+assignment creation receipt; a recreated physical row cannot borrow it.
package struct ExpectedTaskChildWitness: Sendable {
    fileprivate let owner: ExpectedTaskChildOwner
    package let childID: String
    fileprivate let directory: String
    fileprivate let phaseRaw: String
    fileprivate let taskRowID: Int64
    fileprivate let rowID: Int64
    fileprivate let incarnation: Int64
    fileprivate let assignmentID: String
    fileprivate let assignmentRowID: Int64
    fileprivate let assignmentBytes: Int
    fileprivate let assignmentDigest: Data
}

/// Exact assistant response receipt, independent of display parts or provider call identifiers.
package struct ExpectedTaskChildReplyReceipt: Sendable {
    fileprivate let childID: String
    fileprivate let messageID: String
    fileprivate let rowID: Int64
    fileprivate let bytes: Int
    fileprivate let digest: Data
}

/// Terminal update changes the incarnation trigger; the new token is verified before returning success.
package struct ExpectedTaskChildTerminalReceipt: Sendable {
    fileprivate let child: ExpectedTaskChildWitness
    fileprivate let status: String
    fileprivate let incarnation: Int64
    fileprivate let reply: ExpectedTaskChildReplyReceipt?
}

extension DatabaseManager {
    /// - Input: retained owner and exact child assignment.
    /// - Output: child and checked creation receipt, only after both rows commit.
    /// - What: never return a fabricated child on an INSERT failure or create it under a foreign task.
    /// - Dependencies: lifecycleLock, exact parent/task route and current session-incarnation schema.
    package func createExpectedTaskChild(owner: ExpectedTaskChildOwner, title: String,
                                        assignment: String) throws -> (ChatSession, ExpectedTaskChildWitness) {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            let scope = owner.scope.owner
            let directory = scope.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
                ? ChatSession.standaloneProjectKey : scope.storedDirectory
            let child = ChatSession(title: title, directory: directory,
                                    parentSessionID: scope.sessionID, subagentStatus: "running")
            var result: ExpectedTaskChildWitness?
            try connection.transaction(.immediate) {
                guard let active = try activeExpectedChildPhase(owner, on: connection)
                else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                let now = Int64(Date().timeIntervalSince1970)
                let childRow = try connection.run(sessions.insert(sessionId <- child.id,
                    sessionProjectId <- scope.storedProjectID, sessionTitle <- title, sessionCreatedAt <- now,
                    sessionUpdatedAt <- now, sessionDirectory <- directory,
                    sessionParentId <- scope.sessionID, sessionSubagentStatus <- "running"))
                guard childRow > 0, connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                let assignmentID = UUID().uuidString
                let assignmentRow = try insertExpectedChildText(assignment, role: "user",
                    id: assignmentID, childID: child.id, on: connection)
                let token = try expectedChildIncarnation(child.id, on: connection)
                let bytes = Data(assignment.utf8)
                let witness = ExpectedTaskChildWitness(owner: owner, childID: child.id, directory: directory,
                    phaseRaw: active.phase.rawValue, taskRowID: active.rowID, rowID: childRow,
                    incarnation: token, assignmentID: assignmentID,
                    assignmentRowID: assignmentRow, assignmentBytes: bytes.count, assignmentDigest: Data(SHA256.hash(data: bytes)))
                guard try matchesExpectedChild(witness, status: "running", incarnation: token, on: connection)
                else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                result = witness
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return (child, result)
        }
    }

    /// - Input: originally created physical running child.
    /// - Output: true only for the same active original owner, child and immutable assignment.
    /// - What: a missing, replaced or revoked child cannot authorize the next provider request.
    /// - Dependencies: same-connection read transaction.
    package func isExpectedTaskChildCurrent(_ child: ExpectedTaskChildWitness) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var matched = false
            try connection.transaction(.deferred) {
                matched = try matchesExpectedChild(child, status: "running", incarnation: child.incarnation, on: connection)
            }
            return matched && localCommandStorageStamp(on: connection,
                expectedGeneration: child.owner.scope.storage.generation) == child.owner.scope.storage
        }
    }

    /// - Input: observed provider text and original checked running child.
    /// - Output: exact durable assistant response receipt or failure.
    /// - What: validate and append in the same immediate transaction, with no generic upsert.
    /// - Dependencies: parent/child witness and byte-exact fresh message insert.
    package func appendExpectedTaskChildReply(_ text: String, child: ExpectedTaskChildWitness)
        throws -> ExpectedTaskChildReplyReceipt {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: ExpectedTaskChildReplyReceipt?
            try connection.transaction(.immediate) {
                try requireExpectedRunningChild(child, on: connection)
                let id = UUID().uuidString, bytes = Data(text.utf8)
                let row = try insertExpectedChildText(text, role: "assistant", id: id,
                    childID: child.childID, on: connection)
                let receipt = ExpectedTaskChildReplyReceipt(childID: child.childID, messageID: id,
                    rowID: row, bytes: bytes.count, digest: Data(SHA256.hash(data: bytes)))
                try requireExpectedRunningChild(child, on: connection)
                guard try matchesExpectedReply(receipt, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                result = receipt
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return result
        }
    }

    /// - Input: observed tool result and original checked child.
    /// - Output: no value; failure blocks subsequent physical requests.
    /// - What: store a fresh tool-result row and its part atomically, keeping the existing evidence shape.
    /// - Dependencies: exact running child, same-connection INSERT and part identity.
    package func appendExpectedTaskChildTool(name: String, callID: String, result: String,
                                             child: ExpectedTaskChildWitness) throws {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                try requireExpectedRunningChild(child, on: connection)
                let id = UUID().uuidString, partID = UUID().uuidString
                let row = try insertExpectedChildText("", role: "assistant", id: id,
                    childID: child.childID, on: connection)
                let partRow = try connection.run(messageParts.insert(partId <- partID, partMessageId <- id,
                    partType <- "tool_call", partToolName <- name, partToolArgs <- "",
                    partToolResult <- result, partToolCallId <- callID, partSequenceOrder <- 0))
                guard partRow > 0, connection.changes == 1,
                      try matchesExpectedChildTool(childID: child.childID, messageID: id, messageRow: row,
                        partID: partID, partRow: partRow, name: name, callID: callID, result: result, on: connection)
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                try requireExpectedRunningChild(child, on: connection)
            }
        }
    }

    /// - Input: original child, observed terminal outcome and exact last committed response.
    /// - Output: durable terminal receipt or refusal; success needs a real assistant response.
    /// - What: a stale terminal update cannot change a replacement row or falsely complete a task.
    /// - Dependencies: checked owner/child, exact running status CAS and incarnation trigger.
    package func settleExpectedTaskChild(_ child: ExpectedTaskChildWitness, failed: Bool,
        reply: ExpectedTaskChildReplyReceipt?) throws -> ExpectedTaskChildTerminalReceipt {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: ExpectedTaskChildTerminalReceipt?
            try connection.transaction(.immediate) {
                let status = failed ? "failed" : "done"
                guard try matchesExpectedChild(child, status: "running", incarnation: child.incarnation,
                    allowCancelled: failed, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                if !failed {
                    guard let reply, reply.childID.utf8.elementsEqual(child.childID.utf8),
                          try matchesExpectedReply(reply, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                }
                try connection.run("UPDATE main.sessions SET subagent_status=? WHERE id=? COLLATE BINARY AND subagent_status='running' COLLATE BINARY",
                                   status, child.childID)
                guard connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                let terminalToken = try expectedChildIncarnation(child.childID, on: connection)
                guard terminalToken != child.incarnation,
                      try matchesExpectedChild(child, status: status, incarnation: terminalToken,
                        allowCancelled: failed, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                if !failed {
                    guard let reply, try matchesExpectedReply(reply, on: connection)
                    else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                }
                result = .init(child: child, status: status, incarnation: terminalToken, reply: reply)
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return result
        }
    }

    /// - Input: actual committed terminal receipt after a notification callback.
    /// - Output: true only for the new terminal incarnation and original owner/reply.
    /// - What: don't report stale success if a synchronous observer replaced the child.
    /// - Dependencies: same bounded child and reply readers.
    package func isExpectedTaskChildTerminalCurrent(_ receipt: ExpectedTaskChildTerminalReceipt) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                guard try matchesExpectedChild(receipt.child, status: receipt.status, incarnation: receipt.incarnation,
                    allowCancelled: receipt.status == "failed", on: connection) else { return }
                if receipt.status == "done" {
                    guard let reply = receipt.reply, try matchesExpectedReply(reply, on: connection) else { return }
                }
                current = true
            }
            return current && localCommandStorageStamp(on: connection,
                expectedGeneration: receipt.child.owner.scope.storage.generation) == receipt.child.owner.scope.storage
        }
    }

    /// - Input: exact original task/route and caller's transaction.
    /// - Output: active phase for this task only.
    /// - What: working/verifying may create a child; deferred/terminal cannot.
    /// - Dependencies: exact parent task-route read.
    private func activeExpectedChildPhase(_ owner: ExpectedTaskChildOwner, on connection: Connection)
        throws -> (phase: ExpectedTask.Status, rowID: Int64)? {
        let phases: [ExpectedTask.Status] = [.runningParallel, .verifying]
        for phase in phases {
            if let row = try expectedChildParentRow(owner, phase: phase, on: connection) { return (phase, row) }
        }
        return nil
    }

    /// - Input: captured owner, required status and retained connection.
    /// - Output: exact persisted task row under the unchanged physical parent and route.
    /// - What: recheck within every child write, never against another connection.
    /// - Dependencies: composer storage witness and exact task row.
    private func expectedChildParentRow(_ owner: ExpectedTaskChildOwner, phase: ExpectedTask.Status,
                                        on connection: Connection) throws -> Int64? {
        guard localCommandStorageStamp(on: connection, expectedGeneration: owner.scope.storage.generation) == owner.scope.storage,
              try matchesComposerLaunchStorage(owner.persisted, owner: owner.scope.owner, on: connection),
              try readExpectedTaskOwnerRoute(connection, owner: owner.scope.owner, taskID: owner.taskID,
                authoredText: owner.authoredText, status: phase) == owner.route else { return nil }
        let statement = try connection.prepare("""
            SELECT rowid FROM main.expected_tasks WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY
              AND CAST(text AS BLOB)=? AND status=? COLLATE BINARY AND created_at=? LIMIT 2
            """, owner.taskID.uuidString, owner.scope.owner.sessionID, Blob(bytes: Array(owner.authoredText.utf8)),
            phase.rawValue, owner.createdAtSeconds)
        guard let row = try statement.failableNext(), row.count == 1, let id = row[0] as? Int64,
              id > 0, try statement.failableNext() == nil else { return nil }
        return id
    }

    /// - Input: child identity and same connection.
    /// - Output: its permanent physical incarnation token.
    /// - What: rowid reuse after replacement cannot recreate this identity.
    /// - Dependencies: verified incarnation schema and exact BLOB key.
    private func expectedChildIncarnation(_ childID: String, on connection: Connection) throws -> Int64 {
        try RoutedSessionIncarnationSchema.verifyMetadata(on: connection)
        guard let token = try connection.scalar("SELECT incarnation FROM main.routed_session_incarnation WHERE session_id=CAST(? AS BLOB)",
            childID) as? Int64, token > 0 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return token
    }

    /// - Input: original child and expected lifecycle identity.
    /// - Output: same parent/task and exact stored child + assignment, or false.
    /// - What: verify physical row, incarnation and byte-exact assignment independently of task result slots.
    /// - Dependencies: existing exact owner and indexed child/assignment lookups.
    private func matchesExpectedChild(_ child: ExpectedTaskChildWitness, status: String, incarnation: Int64,
        allowCancelled: Bool = false, parentPhase: ExpectedTask.Status? = nil, on connection: Connection) throws -> Bool {
        guard let phase = parentPhase ?? ExpectedTask.Status(rawValue: child.phaseRaw) else { return false }
        let active = try expectedChildParentRow(child.owner, phase: phase, on: connection)
        let cancelled: Int64?
        if allowCancelled { cancelled = try expectedChildParentRow(child.owner, phase: .cancelled, on: connection) }
        else { cancelled = nil }
        guard active == child.taskRowID || cancelled == child.taskRowID,
              try expectedChildIncarnation(child.childID, on: connection) == incarnation else { return false }
        let parent = child.owner.scope.owner
        let statement = try connection.prepare("""
            SELECT c.rowid,m.rowid,CAST(m.content AS BLOB)
            FROM main.sessions c JOIN main.messages m ON m.session_id=c.id COLLATE BINARY
            WHERE c.id=? COLLATE BINARY AND c.parent_session_id=? COLLATE BINARY AND c.project_id=? COLLATE BINARY
              AND c.directory=? COLLATE BINARY AND c.is_archived=0 AND c.subagent_status=? COLLATE BINARY
              AND m.id=? COLLATE BINARY AND m.role='user' COLLATE BINARY AND m.is_finished=1
              AND typeof(m.is_streaming)='integer' AND m.is_streaming=0
              AND typeof(m.content)='text' AND length(CAST(m.content AS BLOB))=? LIMIT 2
            """, child.childID, parent.sessionID, parent.storedProjectID, child.directory, status,
            child.assignmentID, Int64(child.assignmentBytes))
        guard let row = try statement.failableNext(), row.count == 3, row[0] as? Int64 == child.rowID,
              row[1] as? Int64 == child.assignmentRowID, let data = row[2] as? Blob,
              Data(SHA256.hash(data: Data(data.bytes))) == child.assignmentDigest,
              try statement.failableNext() == nil else { return false }
        return true
    }

    /// - Input: exact original child and transaction.
    /// - Output: explicit refusal when any owner evidence is stale.
    /// - What: shared mandatory check before child writes.
    /// - Dependencies: running child witness.
    private func requireExpectedRunningChild(_ child: ExpectedTaskChildWitness, on connection: Connection) throws {
        guard try matchesExpectedChild(child, status: "running", incarnation: child.incarnation, on: connection)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
    }

    /// - Input: fresh message UUID, role and exact content.
    /// - Output: committed-in-transaction physical rowid.
    /// - What: INSERT only; update the exact child timestamp and require one affected session.
    /// - Dependencies: same transaction and binary session identity.
    private func insertExpectedChildText(_ text: String, role: String, id: String, childID: String,
                                         on connection: Connection) throws -> Int64 {
        let now = Int64(Date().timeIntervalSince1970)
        let row = try connection.run(messages.insert(messageId <- id, messageSessionId <- childID,
            messageRole <- role, messageContent <- text, messageCreatedAt <- now,
            messageIsFinished <- true, messageIsStreaming <- false))
        guard row > 0, connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        try connection.run("UPDATE main.sessions SET updated_at=? WHERE id=? COLLATE BINARY", now, childID)
        guard row > 0, connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return row
    }

    /// - Input: actual inserted tool message/part IDs and observed result.
    /// - Output: both stored physical rows match the original result exactly.
    /// - What: detect ignored or rewritten trigger output before the transaction becomes evidence.
    /// - Dependencies: exact BINARY comparisons.
    private func matchesExpectedChildTool(childID: String, messageID: String, messageRow: Int64,
        partID: String, partRow: Int64, name: String, callID: String, result: String, on connection: Connection) throws -> Bool {
        let statement = try connection.prepare("""
            SELECT m.rowid,p.rowid FROM main.messages m JOIN main.message_parts p ON p.message_id=m.id COLLATE BINARY
            WHERE m.id=? COLLATE BINARY AND m.session_id=? COLLATE BINARY AND m.role='assistant' COLLATE BINARY
              AND m.is_finished=1 AND typeof(m.is_streaming)='integer' AND m.is_streaming=0
              AND CAST(m.content AS BLOB)=x'' AND p.id=? COLLATE BINARY
              AND p.type='tool_call' COLLATE BINARY AND p.content IS NULL AND CAST(p.tool_name AS BLOB)=?
              AND CAST(p.tool_args AS BLOB)=x'' AND CAST(p.tool_result AS BLOB)=? AND CAST(p.tool_call_id AS BLOB)=?
              AND p.sequence_order=0 LIMIT 2
            """, messageID, childID, partID, Blob(bytes: Array(name.utf8)),
            Blob(bytes: Array(result.utf8)), Blob(bytes: Array(callID.utf8)))
        guard let row = try statement.failableNext(), row.count == 2,
              row[0] as? Int64 == messageRow, row[1] as? Int64 == partRow,
              try statement.failableNext() == nil else { return false }
        return true
    }

    /// - Input: exact original parent/task and two opaque, distinct child terminal receipts.
    /// - Output: true only for original worker and verifier under its committed parent.
    /// - What: permit revalidation after the legitimate phase shift, never mint proof from child IDs or display strings.
    /// - Dependencies: original checked child incarnation, assignment and byte-exact final raw reply.
    func validateStrategyTerminalPair(_ owner: ExpectedTaskChildOwner, taskRow: Int64,
        worker: ExpectedTaskChildTerminalReceipt, verifier: ExpectedTaskChildTerminalReceipt,
        workerID: String, verifierID: String, workerText: String, verifierText: String,
        on connection: Connection) throws -> Bool {
        let final = verifierText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.last { !$0.isEmpty }
        guard final == "VERDICT: PASS", !workerID.utf8.elementsEqual(verifierID.utf8),
              !workerText.isEmpty, workerText.utf8.count <= 262_144, verifierText.utf8.count <= 262_144,
              !workerText.utf8.contains(0), !verifierText.utf8.contains(0),
              try expectedChildParentRow(owner, phase: .done, on: connection) == taskRow
        else { return false }
        let slots = try connection.prepare("""
            SELECT CAST(child_session_id AS BLOB),CAST(verify_session_id AS BLOB)
            FROM main.expected_tasks WHERE rowid=? AND id=? COLLATE BINARY AND status='done' COLLATE BINARY LIMIT 2
            """, taskRow, owner.taskID.uuidString)
        guard let row = try slots.failableNext(), row.count == 2,
              let workerSlot = row[0] as? Blob, let verifierSlot = row[1] as? Blob,
              Data(workerSlot.bytes) == Data(workerID.utf8), Data(verifierSlot.bytes) == Data(verifierID.utf8),
              try slots.failableNext() == nil
        else { return false }
        return try matchesStrategyTerminal(worker, owner: owner, taskRow: taskRow, phase: .runningParallel,
            childID: workerID, text: workerText, on: connection)
            && matchesStrategyTerminal(verifier, owner: owner, taskRow: taskRow, phase: .verifying,
                childID: verifierID, text: verifierText, on: connection)
    }

    /// - Input: one opaque terminal receipt and its original expected phase.
    /// - Output: exact current physical child and raw terminal reply match.
    /// - What: reject role swaps, stitched/altered report text, replaced assignment, foreign owner or stale incarnation.
    /// - Dependencies: existing child/parent/reply proof.
    private func matchesStrategyTerminal(_ terminal: ExpectedTaskChildTerminalReceipt, owner: ExpectedTaskChildOwner,
        taskRow: Int64, phase: ExpectedTask.Status, childID: String, text: String, on connection: Connection) throws -> Bool {
        let child = terminal.child
        let bytes = Data(text.utf8)
        guard terminal.status == "done", child.taskRowID == taskRow, child.phaseRaw == phase.rawValue,
              child.childID.utf8.elementsEqual(childID.utf8), child.owner.taskID == owner.taskID,
              child.owner.createdAtSeconds == owner.createdAtSeconds, child.owner.scope.owner == owner.scope.owner,
              child.owner.scope.storage == owner.scope.storage, child.owner.persisted == owner.persisted,
              child.owner.route == owner.route, child.owner.authoredText.utf8.elementsEqual(owner.authoredText.utf8),
              let reply = terminal.reply, reply.childID.utf8.elementsEqual(childID.utf8),
              reply.bytes == bytes.count, reply.digest == Data(SHA256.hash(data: bytes))
        else { return false }
        return try matchesExpectedChild(child, status: "done", incarnation: terminal.incarnation,
            parentPhase: .done, on: connection) && matchesExpectedReply(reply, on: connection)
    }

    /// - Input: exact assistant response receipt and retained transaction.
    /// - Output: same physical reply row, finished role and original bytes.
    /// - What: terminal success must cite real stored provider output.
    /// - Dependencies: indexed binary message lookup and SHA-256 digest.
    private func matchesExpectedReply(_ reply: ExpectedTaskChildReplyReceipt, on connection: Connection) throws -> Bool {
        let statement = try connection.prepare("""
            SELECT rowid,CAST(content AS BLOB) FROM main.messages
            WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY AND role='assistant' COLLATE BINARY
              AND is_finished=1 AND typeof(is_streaming)='integer' AND is_streaming=0
              AND typeof(content)='text' AND length(CAST(content AS BLOB))=? LIMIT 2
            """, reply.messageID, reply.childID, Int64(reply.bytes))
        guard let row = try statement.failableNext(), row.count == 2, row[0] as? Int64 == reply.rowID,
              let blob = row[1] as? Blob, Data(SHA256.hash(data: Data(blob.bytes))) == reply.digest,
              try statement.failableNext() == nil else { return false }
        return true
    }
}
