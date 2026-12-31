import CryptoKit
import Darwin
import Foundation
import MyCoderCore
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Large synthetic routed incarnation v18 migration", .serialized)
struct RoutedSessionIncarnationLargeMigrationTests {
    private let projectCount = 4
    private let chatCount = 32
    private let mib: Int64 = 1_048_576

    @Test("Actual approximately 32 MiB v17 history migrates intact; forced stamp refusal rolls back and retains backup",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_LARGE_V17_MIGRATION"] == "1"),
          arguments: [false, true])
    func largeSyntheticV17HistoryAndRecovery(refuseStamp: Bool) throws {
        let scratch = try makePrivateScratch()
        defer {
            do { try FileManager.default.removeItem(at: scratch) }
            catch { Issue.record("Failed to remove the exact private synthetic migration fixture") }
        }
        let url = scratch.appendingPathComponent("synthetic-v17.sqlite")
        let backup = url.appendingPathExtension("pre-v18-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }

        try #require(db.startupReadReceipt != nil)
        let before: HistorySnapshot
        let logicalBytes: Int64
        let predecessorCookie: Int64
        do {
            let sql = try #require(db.db)
            try seedHistory(db, sql: sql)
            try seedV17RemoteRecords(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM main.schema_version WHERE version>17")
            try sql.run("INSERT OR IGNORE INTO main.schema_version(version,migrated_at) VALUES(17,1704067200)")
            try DatabaseStartupReadVerification.verify(sql, schemaVersion: 17)
            try RoutedSessionIncarnationSchema.requireUninstalled(on: sql)
            logicalBytes = try allocatedBytes(sql)
            try #require((32 * mib...34 * mib).contains(logicalBytes))
            before = try historySnapshot(sql)
            try #require(before.counts.count == 7)
            try #require(before.counts[0] == projectCount && before.counts[1] == chatCount)
            try #require(before.counts[2] > 100 && before.counts[3] == before.counts[2] * 2)
            try #require(before.counts[4...6].elementsEqual([chatCount, 2, 1]))
            if refuseStamp {
                try sql.execute("""
                    CREATE TRIGGER synthetic_reject_large_v18 BEFORE INSERT ON schema_version WHEN NEW.version=18
                    BEGIN SELECT RAISE(ABORT,'synthetic large v18 stamp refusal'); END
                    """)
            }
            predecessorCookie = try #require(try sql.scalar("PRAGMA schema_version") as? Int64)
        }
        db.disconnectForReset()
        try #require(!FileManager.default.fileExists(atPath: backup.path))

        let started = ContinuousClock.now
        db.reopenAfterReset()
        print("Synthetic v17 bytes=\(logicalBytes), forcedStamp=\(refuseStamp), first open elapsed=\(started.duration(to: .now))")
        var retainedBackupDigest: Data?
        if refuseStamp {
            #expect(db.startupReadReceipt == nil)
            do {
                let failed = try #require(db.db)
                try assertPredecessor(failed, before: before)
                #expect(try failed.scalar("PRAGMA schema_version") as? Int64 == predecessorCookie)
                // The retained snapshot must be genuinely standalone and unchanged by another rejected attempt.
                try assertBackup(at: backup, before: before)
                retainedBackupDigest = try fileDigest(backup)
                do {
                    try db.runMigrationsIfNeeded(on: failed)
                    Issue.record("The deliberately installed stamp trigger must reject the real migration")
                } catch {
                    #expect(String(describing: error).contains("synthetic large v18 stamp refusal"))
                }
                try assertPredecessor(failed, before: before)
                #expect(try failed.scalar("PRAGMA schema_version") as? Int64 == predecessorCookie)
                #expect(try fileDigest(backup) == retainedBackupDigest)
                // Remove only the deliberate private source trigger, never the retained backup.
                try failed.execute("DROP TRIGGER main.synthetic_reject_large_v18")
            }
            db.disconnectForReset()
            let retryStarted = ContinuousClock.now
            db.reopenAfterReset()
            print("Synthetic v17 retry open elapsed=\(retryStarted.duration(to: .now))")
        }

        let identities = try assertMigrated(db, before: before)
        try assertBackup(at: backup, before: before)
        let firstBackupDigest = try fileDigest(backup)
        if let retainedBackupDigest { #expect(firstBackupDigest == retainedBackupDigest) }

        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(try assertMigrated(db, before: before) == identities)
        #expect(try fileDigest(backup) == firstBackupDigest)
    }

    /// Only the explicitly isolated test root is accepted. No ambient Foundation temporary URL,
    /// working directory, user profile, or guessed location is used for the database.
    private func makePrivateScratch() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        let raw = try #require(env["MYCODER_TEST_TMP"])
        let tmp = try #require(env["TMPDIR"])
        let rootPath = try physicalPrivatePath(raw)
        try #require(try physicalPrivatePath(tmp) == rootPath)
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        try requireOwnedPrivateDirectory(root)
        let homeValue = try #require(env["HOME"])
        try #require(homeValue == env["CFFIXED_USER_HOME"] && homeValue == env["ZDOTDIR"])
        let homePath = try physicalPrivatePath(homeValue)
        try #require(homePath.hasPrefix(rootPath + "/"))
        let home = URL(fileURLWithPath: homePath, isDirectory: true)
        try requireOwnedPrivateDirectory(home)

        let scratch = root.appendingPathComponent("large-v17-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try #require(try physicalPrivatePath(scratch.path).hasPrefix(rootPath + "/"))
        try requireOwnedPrivateDirectory(scratch)
        return scratch
    }

    /// Foundation can spell macOS temporary paths without the /private prefix.
    /// Accept only both known Darwin aliases, then require POSIX realpath to
    /// match the expected physical spelling exactly; any other symlink is refused.
    private func physicalPrivatePath(_ raw: String) throws -> String {
        try #require(raw.hasPrefix("/") && !raw.utf8.contains(0))
        let normalized = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL.path
        let expected = normalized.hasPrefix("/tmp/") || normalized.hasPrefix("/var/folders/")
            ? "/private" + normalized : normalized
        try #require(expected.hasPrefix("/private/tmp/") || expected.hasPrefix("/private/var/folders/"))
        let pointer = raw.withCString { Darwin.realpath($0, nil) }
        let resolved = try #require(pointer)
        defer { Darwin.free(resolved) }
        let physical = String(cString: resolved)
        try #require(physical.utf8.elementsEqual(expected.utf8))
        return physical
    }

    /// - Input: a directory known to be part of the synthetic fixture.
    /// - Output: verified owner and private mode, otherwise test admission fails before SQLite is opened.
    /// - What: ensure migration cannot operate on a borrowed/shared path.
    /// - Dependencies: read-only filesystem metadata.
    private func requireOwnedPrivateDirectory(_ url: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let owner = try #require(attrs[.ownerAccountID] as? NSNumber)
        let mode = try #require(attrs[.posixPermissions] as? NSNumber)
        try #require(attrs[.type] as? FileAttributeType == .typeDirectory)
        try #require(owner.uint32Value == geteuid() && mode.intValue & 0o777 == 0o700)
    }

    private func allocatedBytes(_ sql: Connection) throws -> Int64 {
        let pages = try #require(try sql.scalar("PRAGMA page_count") as? Int64)
        let size = try #require(try sql.scalar("PRAGMA page_size") as? Int64)
        return pages * size
    }

    private func projectRoot(_ index: Int) -> String { "/synthetic/large-v17/project-\(index)" }
    private func chatID(_ index: Int) -> String { "large-v17-chat-\(index)" }

    /// Production chat, part, route and draft insertion APIs; no providers or real project paths.
    /// Bound allocation by SQLite's logical page count, not by an assumed row payload size.
    private func seedHistory(_ db: DatabaseManager, sql: Connection) throws {
        for project in 0..<projectCount {
            let root = projectRoot(project)
            try db.insertProject(id: root, name: "Synthetic project \(project)", path: root,
                                 stableId: "large-v17-stable-\(project)")
        }
        for chat in 0..<chatCount {
            let root = projectRoot(chat % projectCount), id = chatID(chat)
            try db.insertSession(id: id, projectId: root, title: "Synthetic chat \(chat)", directory: root,
                                 modelId: "synthetic-model", providerId: "synthetic-provider")
            try db.setSessionRoute(sessionId: id, projectPath: root)
            try db.setSessionContextMode(sessionId: id, modeRaw: "normal")
            try #require(try db.setSessionDraft(sessionId: id, text: "Synthetic draft \(chat)", attachmentsJSON: "[]"))
        }
        let image = Data((0..<(96 * 1024)).map {
            UInt8(truncatingIfNeeded: ($0 &* 73) ^ ($0 >> 3))
        }).base64EncodedString()
        let body = String(repeating: "synthetic history restore fixture ไทย текст; ", count: 64)
        let tool = String(repeating: "synthetic tool result; ", count: 256)
        try sql.transaction(.immediate) {
            var index = 0
            while try allocatedBytes(sql) < 32 * mib && index < 1024 {
                let id = chatID(index % chatCount)
                let human = "large-v17-human-\(index)", answer = "large-v17-answer-\(index)"
                try db.insertMessage(id: human, sessionId: id, role: "user", content: "Request \(index): " + body)
                try db.insertMessagePart(id: human + "-text", messageId: human, type: "text", content: body, sequenceOrder: 0)
                try db.insertMessagePart(id: human + "-image", messageId: human, type: "image",
                                         content: "image/png|" + image, sequenceOrder: 1)
                try db.insertMessage(id: answer, sessionId: id, role: "assistant", content: "Answer \(index): " + body,
                                     modelId: "synthetic-model", providerId: "synthetic-provider", reasoning: "Synthetic reasoning")
                try db.insertMessagePart(id: answer + "-tool", messageId: answer, type: "tool_call",
                                         toolName: "synthetic_tool", toolArgs: "{\"index\":\(index)}",
                                         toolResult: tool, toolCallId: "synthetic-call-\(index)", sequenceOrder: 0)
                try db.insertMessagePart(id: answer + "-text", messageId: answer, type: "text", content: body, sequenceOrder: 1)
                index += 1
            }
            // SQLite BLOB projection detects silent embedded-NUL truncation during migration.
            try sql.run("UPDATE main.messages SET content=CAST(? AS TEXT) WHERE id='large-v17-human-0'",
                        Blob(bytes: Array("raw\u{0}history ไทย текст".utf8)))
            try sql.run("UPDATE main.message_parts SET content=CAST(? AS TEXT) WHERE id='large-v17-human-0-text'",
                        Blob(bytes: Array("raw\u{0}part".utf8)))
            try sql.run("UPDATE main.sessions SET draft_text=CAST(? AS TEXT) WHERE id=?",
                        Blob(bytes: Array("raw\u{0}draft".utf8)), chatID(0))
        }
        try #require(try allocatedBytes(sql) >= 32 * mib)
    }

    /// Real v17 registry: one revised inactive metadata record plus a revoked tombstone.
    /// The .invalid host is only typed data; no network/credential/SSH operation exists here.
    private func seedV17RemoteRecords(on sql: Connection) throws {
        let project = try #require(ProjectRemoteTarget.Project(stableID: "large-v17-stable-0",
                                                               registeredRoot: projectRoot(0)))
        let endpoint = try #require(ProjectRemoteTarget.Endpoint(host: "fixture.invalid", login: "test", port: 2222))
        let pin = Data(repeating: 7, count: 32)
        let first = try ProjectRemoteTargetStore.create(project: project, endpoint: endpoint,
            remoteRoot: "/synthetic/remote", hostKeySHA256: pin, on: sql)
        _ = try ProjectRemoteTargetStore.replace(first, endpoint: endpoint, remoteRoot: "/synthetic/remote-revised",
                                                 hostKeySHA256: pin, on: sql)
        let revoked = try ProjectRemoteTargetStore.create(project: project, endpoint: endpoint,
            remoteRoot: "/synthetic/remote-retired", hostKeySHA256: pin, on: sql)
        try ProjectRemoteTargetStore.revoke(revoked, on: sql)
        try #require(try sql.scalar("SELECT COUNT(*) FROM main.project_remote_target WHERE state='recorded' AND revision=2") as? Int64 == 1)
        try #require(try sql.scalar("SELECT COUNT(*) FROM main.project_remote_target WHERE state='revoked'") as? Int64 == 1)
    }

    private struct HistorySnapshot: Equatable {
        let counts: [Int]
        let digest: Data
    }

    private func quoteIdentifier(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Fixed seven actual application tables, ordered physical rows; all existing column names,
    /// SQLite storage classes, null boundaries and bytes enter a streaming digest.
    /// No transcript/photo array is retained in memory and no text decoding substitutes for BLOB bytes.
    private func historySnapshot(_ sql: Connection) throws -> HistorySnapshot {
        let tables = ["projects", "sessions", "messages", "message_parts", "session_routes",
                      "project_remote_target", "project_remote_target_state"]
        var hash = SHA256()
        var counts: [Int] = []
        for table in tables {
            appendField(Data(table.utf8), to: &hash)
            let names = try SQLiteSafeQuery.rows(sql.prepare("SELECT name FROM pragma_table_info(?) ORDER BY cid", table))
            let columns = try names.map { row in
                try #require(row.count == 1)
                return try #require(row[0] as? String)
            }
            try #require(!columns.isEmpty)
            for name in columns { appendField(Data(name.utf8), to: &hash) }
            let expressions = (["rowid"] + columns.map(quoteIdentifier)).flatMap {
                ["CAST(typeof(\($0)) AS BLOB)", "CAST(\($0) AS BLOB)"]
            }.joined(separator: ",")
            let query = "SELECT \(expressions) FROM main.\(quoteIdentifier(table)) ORDER BY rowid"
            let stmt = try sql.prepare(query)
            var count = 0
            while let row = try stmt.failableNext() {
                hash.update(data: Data([0xff]))
                for value in row {
                    if let value {
                        let blob = try #require(value as? Blob)
                        appendField(Data(blob.bytes), to: &hash)
                    } else { hash.update(data: Data([0])) }
                }
                count += 1
            }
            hash.update(data: Data([0xfe]))
            counts.append(count)
        }
        return .init(counts: counts, digest: Data(hash.finalize()))
    }

    private func appendField(_ bytes: Data, to hash: inout SHA256) {
        var length = UInt64(bytes.count).bigEndian
        hash.update(data: Data([1]))
        hash.update(data: withUnsafeBytes(of: &length) { Data($0) })
        hash.update(data: bytes)
    }

    private func fileDigest(_ url: URL) throws -> Data {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var hash = SHA256()
        while let bytes = try reader.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        return Data(hash.finalize())
    }

    private func assertPredecessor(_ sql: Connection, before: HistorySnapshot) throws {
        #expect(try sql.scalar("SELECT MAX(version) FROM main.schema_version") as? Int64 == 17)
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: 17)
        try RoutedSessionIncarnationSchema.requireUninstalled(on: sql)
        #expect(try historySnapshot(sql) == before)
    }

    private func assertBackup(at url: URL, before: HistorySnapshot) throws {
        let previous = try Connection(url.path, readonly: true)
        try assertPredecessor(previous, before: before)
        #expect(try previous.scalar("PRAGMA quick_check") as? String == "ok")
    }

    /// - Input: actual reopened v18 database plus the pre-migration data digest.
    /// - Output: every original persisted session has a unique and readable permanent owner ID.
    /// - What: verify no history/draft/route/remote record changed; compare same IDs across reopen.
    /// - Dependencies: production startup verifier and original registered owner capture.
    private func assertMigrated(_ db: DatabaseManager, before: HistorySnapshot) throws -> [Int64] {
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: 18)
        #expect(try historySnapshot(sql) == before)
        #expect(try sql.scalar("PRAGMA quick_check") as? String == "ok")
        let rows = try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT incarnation FROM main.routed_session_incarnation ORDER BY session_id
            """))
        let identities = try rows.map { row in
            try #require(row.count == 1)
            return try #require(row[0] as? Int64)
        }
        try #require(identities.count == chatCount && Set(identities).count == chatCount)
        for index in 0..<chatCount {
            let scope = try db.readOrdinaryHistoryScope(sessionID: chatID(index),
                expectedDirectory: projectRoot(index % projectCount), expectedGeneration: generation)
            let owner = try #require(try db.captureRoutedProjectRegistry(scope))
            #expect(try db.isRoutedProjectRegistryCurrent(owner))
        }
        return identities
    }
}
