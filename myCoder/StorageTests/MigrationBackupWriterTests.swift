import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderStorage
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite("SQLite migration snapshot writer")
struct MigrationBackupWriterTests {
    @Test("Copies all committed rows from rollback and WAL, then the standalone backup reopens",
          arguments: [false, true])
    func copiesConsistentSnapshot(wal: Bool) throws {
        try inTemporaryDirectory { directory in
            let (source, canonical, db) = try openFixture(directory, wal: wal)
            let before = try Data(contentsOf: source)
            let sidecar = URL(fileURLWithPath: source.path + "-wal")
            let walBefore = wal ? try Data(contentsOf: sidecar) : nil
            #expect(try db.scalar("SELECT count(*) FROM messages") as? Int64 == 2)
            let outcome = try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            #expect(outcome == .published)
            #expect(MigrationBackupValidation.canRetain(canonical))
            let copy = try Connection(canonical.path, readonly: true)
            #expect(try copy.scalar("SELECT count(*) FROM messages") as? Int64 == 2)
            #expect(try copy.scalar("SELECT content FROM messages WHERE id='second'") as? String == "second committed row")
            #expect(try copy.scalar("PRAGMA quick_check(1)") as? String == "ok")
            #expect(try db.scalar("PRAGMA busy_timeout") as? Int64 == 12)
            #expect(try Data(contentsOf: source) == before)
            if wal { #expect(try Data(contentsOf: sidecar) == walBefore) }
            let attributes = try FileManager.default.attributesOfItem(atPath: canonical.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            try expectNoStagingOrBackupSidecars(directory, canonical: canonical)
        }
    }

    @Test("An existing canonical name remains byte-identical and is not treated as verified")
    func preservesExistingDestination() throws {
        try inTemporaryDirectory { directory in
            let (source, canonical, db) = try openFixture(directory, wal: true)
            let old = Data("pre-existing no-overwrite sentinel".utf8)
            try old.write(to: canonical)
            let result = try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            #expect(result == .alreadyPresent)
            #expect(try Data(contentsOf: canonical) == old)
            #expect(!MigrationBackupValidation.canRetain(canonical))
            try expectNoStagingOrBackupSidecars(directory, canonical: canonical)
        }
    }

    @Test("A symbolic-link destination is never followed or overwritten")
    func existingSymbolicLinkIsUntouched() throws {
        try inTemporaryDirectory { directory in
            let (source, canonical, db) = try openFixture(directory, wal: false)
            let protected = directory.appendingPathComponent("independent-fixture")
            let original = Data("protected by no-follow publication".utf8)
            try original.write(to: protected)
            try FileManager.default.createSymbolicLink(at: canonical, withDestinationURL: protected)
            let result = try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            #expect(result == .alreadyPresent)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: canonical.path) == protected.path)
            #expect(try Data(contentsOf: protected) == original)
            try expectNoStagingOrBackupSidecars(directory, canonical: canonical)
        }
    }

    @Test("The writer cannot copy an unrelated captured connection into this backup name")
    func mismatchedSourceDoesNotPublish() throws {
        try inTemporaryDirectory { directory in
            let (source, destination, _) = try openFixture(directory, wal: false)
            let unrelated = directory.appendingPathComponent("another-fixture.db")
            try LegacyMigrationBackupFixture.create(at: unrelated)
            let db = try Connection(unrelated.path)
            let original = try Data(contentsOf: unrelated)
            #expect(throws: (any Error).self) {
                try MigrationBackupWriter.write(from: db, at: source, to: destination)
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(try Data(contentsOf: unrelated) == original)
            try expectNoStagingOrBackupSidecars(directory, canonical: destination)
        }
    }

    @Test("An orphaned canonical companion blocks a new publication and is never altered",
          arguments: ["-wal", "-shm", "-journal", "-wal-link"])
    func refusesOrphanedCanonicalCompanions(kind: String) throws {
        try inTemporaryDirectory { directory in
            let (source, canonical, db) = try openFixture(directory, wal: false)
            let isLink = kind == "-wal-link"
            let companion = URL(fileURLWithPath: canonical.path + (isLink ? "-wal" : kind))
            let dangling = directory.appendingPathComponent("does-not-exist")
            let original = Data("orphaned canonical companion".utf8)
            if isLink {
                try FileManager.default.createSymbolicLink(at: companion, withDestinationURL: dangling)
            } else {
                try original.write(to: companion)
            }
            let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            #expect(throws: (any Error).self) {
                try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            }
            #expect(!FileManager.default.fileExists(atPath: canonical.path))
            if isLink {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: companion.path) == dangling.path)
                #expect(!FileManager.default.fileExists(atPath: dangling.path))
            } else {
                #expect(try Data(contentsOf: companion) == original)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == before)
        }
    }

    @Test("A concurrent winner at final publication is preserved")
    func exclusivePublishKeepsWinner() throws {
        try inTemporaryDirectory { directory in
            let stage = directory.appendingPathComponent("staged-fixture")
            let final = directory.appendingPathComponent("mycoder.db.pre-v9-backup")
            let racingBytes = Data("winner".utf8)
            let stageBytes = Data("later contender".utf8)
            try stageBytes.write(to: stage)
            try racingBytes.write(to: final)
            let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard dir >= 0 else { throw CocoaError(.fileReadUnknown) }
            defer { _ = close(dir) }
            let result = try MigrationBackupWriter.publishExclusive(stage.lastPathComponent,
                                                                      as: final.lastPathComponent, directory: dir)
            #expect(result == .alreadyPresent)
            #expect(try Data(contentsOf: final) == racingBytes)
            #expect(try Data(contentsOf: stage) == stageBytes)
        }
    }

    @Test("Unverified, expired, or actively writing sources do not publish")
    func failsWithoutPublishing() throws {
        try inTemporaryDirectory { directory in
            let (source, canonical, db) = try openFixture(directory, wal: true)
            let before = try Data(contentsOf: source)
            #expect(throws: (any Error).self) {
                try MigrationBackupWriter.write(from: db, at: source, to: canonical, budgetNanoseconds: 0)
            }
            try db.run("BEGIN IMMEDIATE TRANSACTION")
            defer { _ = try? db.run("ROLLBACK") }
            #expect(throws: (any Error).self) {
                try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            }
            #expect(!FileManager.default.fileExists(atPath: canonical.path))
            #expect(try Data(contentsOf: source) == before)
            try expectNoStagingOrBackupSidecars(directory, canonical: canonical)
        }
        try inTemporaryDirectory { directory in
            let source = directory.appendingPathComponent("mycoder.db")
            let canonical = source.appendingPathExtension("pre-v8-backup")
            let db = try Connection(source.path)
            try db.run("CREATE TABLE unrelated(data TEXT)")
            let before = try Data(contentsOf: source)
            #expect(throws: (any Error).self) {
                try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            }
            #expect(!FileManager.default.fileExists(atPath: canonical.path))
            #expect(try Data(contentsOf: source) == before)
            try expectNoStagingOrBackupSidecars(directory, canonical: canonical)
        }
    }

    @Test("A rollback journal lock respects the source's own configured busy timeout")
    func busySourceDoesNotPublish() throws {
        try inTemporaryDirectory { directory in
            let (source, canonical, db) = try openFixture(directory, wal: false)
            let lock = try Connection(source.path)
            try lock.run("BEGIN EXCLUSIVE TRANSACTION")
            defer { _ = try? lock.run("ROLLBACK") }
            #expect(throws: (any Error).self) {
                try MigrationBackupWriter.write(from: db, at: source, to: canonical)
            }
            #expect(!FileManager.default.fileExists(atPath: canonical.path))
            #expect(try db.scalar("PRAGMA busy_timeout") as? Int64 == 12)
            try expectNoStagingOrBackupSidecars(directory, canonical: canonical)
        }
    }

    /// - Input: test body operating on its own temporary directory.
    /// - Output: none; propagates fixture errors.
    /// - What: isolates the SQLite files and tests from any installed application.
    /// - Dependencies: FileManager.
    private func inTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let raw = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("sqlite-snapshot-writer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raw) }
        try body(raw.resolvingSymlinksInPath())
    }

    /// - Input: fixture directory and whether the synthetic source uses WAL.
    /// - Output: source URL, canonical destination, and live SQLite connection.
    /// - What: starts with one checkpointed message, then commits one additional message.
    /// - Dependencies: LegacyMigrationBackupFixture, SQLite.
    private func openFixture(_ directory: URL, wal: Bool) throws -> (URL, URL, Connection) {
        let source = directory.appendingPathComponent("mycoder.db")
        let canonical = source.appendingPathExtension("pre-v9-backup")
        try LegacyMigrationBackupFixture.create(at: source)
        let db = try Connection(source.path)
        db.busyTimeout = 0.012
        if wal { try db.execute("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0") }
        try db.run("INSERT INTO messages (id, session_id, role, content, created_at) VALUES (?, ?, ?, ?, ?)",
                   "second", "fixture-chat", "assistant", "second committed row", 2)
        return (source, canonical, db)
    }

    /// - Input: fixture directory and canonical destination.
    /// - Output: none; records unexpected remaining writer files.
    /// - What: checks that no staging or backup sidecar name remains after the writer returns.
    /// - Dependencies: FileManager.
    private func expectNoStagingOrBackupSidecars(_ directory: URL, canonical: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(!names.contains { $0.hasPrefix(".mycoder-migration-") })
        #expect(!names.contains { $0.hasPrefix(canonical.lastPathComponent + "-") })
    }
}
