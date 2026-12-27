import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderServices

@Suite("Recorded file journal and local Git commits")
struct PassiveRecordedFileRevisionTests {
    private typealias Row = PassiveRecordedFileJournal.Row
    private typealias Revision = PassiveRecordedFileRevision
    private let old = "local v1\n"
    private let new = "local v2 🐈\n"

    @Test("The two recorded paths match HEAD, while another file, a proposal and later working changes stay out")
    func exactTwoPaths() async throws {
        let repo = try Repository()
        defer { repo.dispose() }
        let names = ["Sources/Hint.swift", "docs/Read me.md"]
        try repo.commit(Dictionary(uniqueKeysWithValues: names.map { ($0, old) }))
        try repo.commit([names[0]: new, names[1]: new, "unrelated.md": "a different task"])
        let expected = try repo.run(["rev-parse", "HEAD"])
        try repo.write("post-commit", at: names[0])
        let status = try repo.run(["status", "--porcelain"])
        let rows = [row(1, names[0]), row(2, names[1]), row(3, "no-change.swift")]
        #expect(rows[0].fileCategory == .source && rows[1].fileCategory == .documentation)
        let journal = try repo.journal(rows)
        #expect(Revision.canCompare(journal))
        let result = await Revision.compare(journal)
        #expect(result?.commit == expected)
        #expect(result?.paths == names)
        #expect(result?.committedUTC.hasSuffix("Z") == true)
        for (earlier, omitted) in [(true, false), (false, true), (true, true)] {
            // The visible paths still match, but undisclosed records might
            // include another transition on one of those exact paths.
            let partial = try repo.journal(rows, hasEarlierRecords: earlier, hasOmittedPaths: omitted)
            #expect(!Revision.canCompare(partial))
            #expect(await Revision.compare(partial) == nil)
        }
        #expect(try repo.run(["status", "--porcelain"]) == status)
        #expect(try repo.run(["rev-parse", "HEAD"]) == expected)
    }

    @Test("Same path with different bytes, timestamp or source is insufficient")
    func rejectUnprovenPaths() async throws {
        let repo = try Repository()
        defer { repo.dispose() }
        let file = "Sources/Hint.swift"
        try repo.commit([file: old])
        try repo.commit([file: new])
        for candidate in [row(1, file, before: "other"), row(1, file, after: "other"),
                          row(1, file, utc: "2400-12-01T12:00:00Z")] {
            let result = await Revision.compare(try repo.journal([candidate]))
            #expect(result?.paths == [])
        }
        let invalid: [[Row]] = [
            [row(1, file, after: old)],
            [row(1, file, source: nil)],
            [row(1, file, canUndo: false)],
            [row(1, file, utc: nil)],
            [row(1, "../Hint.swift")],
            [row(1, "/outside/Hint.swift")],
            [row(1, ".git/config")],
            [row(2, file), row(1, file)],
            [row(2, file, before: "step2"), row(1, file, after: "step1")],
            [row(2, file, before: new, after: old), row(1, file)]
        ]
        for batch in invalid {
            let journal = try repo.journal(batch)
            #expect(!Revision.canCompare(journal))
            #expect(await Revision.compare(journal) == nil)
        }
    }

    @Test("One continuous chain matches once, a new file is proved, and uncommitted state is never a commit")
    func chainAndNewFile() async throws {
        let repo = try Repository()
        defer { repo.dispose() }
        let file = "Sources/HintTests.swift", created = "docs/[notes].md"
        let other = "docs/n.md"
        let rows = [row(3, file, before: "step"), row(2, file, after: "step"),
                    row(1, created, creation: true)]
        #expect(rows[0].fileCategory == .test)
        let journal = try repo.journal(rows)
        #expect(await Revision.compare(journal) == nil)
        try repo.commit([file: old])
        try repo.commit([file: new, created: new, other: new])
        let result = await Revision.compare(journal)
        #expect(result?.paths == [file, created])
        try repo.commit(["docs/other.md": "unrelated"])
        let later = await Revision.compare(journal)
        #expect(later?.paths == [])
    }

    @Test("The same isolated saved request records two actual changes, then compares their exact local commit")
    func composedRecordedRequestRevision() async throws {
        // The pre-existing undo fixture chooses this process's test-only
        // database. Refuse to open it unless the test boundary is proved.
        try #require(TestRunDetector.isRunningTests)
        let home = try isolatedUndoHome()
        let repo = try Repository()
        defer { repo.dispose() }
        let undo = try ProjectUndoManager(projectPath: repo.root.path)
        let project = undo.db.projectPath
        defer { ProjectDatabaseManager.evictProject(projectPath: project, homeDirectory: home) }
        let databaseURL = MyCoderPaths.globalDatabaseURL(homeDirectory: home)
        try #require(undo.db.databaseFileURL.standardizedFileURL == databaseURL.standardizedFileURL)
        let db = DatabaseManager(preparingAt: databaseURL)
        defer { db.disconnectForReset() }
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let unique = UUID().uuidString
        let chat = "revision-chat-" + unique, answer = "revision-assistant-" + unique
        let other = "other-assistant-" + unique, proposal = "proposal-" + unique
        try db.insertProject(id: project, name: "Synthetic revision", path: project)
        try db.insertSession(id: chat, projectId: project, title: "Synthetic revision", directory: project)
        try undo.db.insertSession(id: chat, title: "Synthetic revision", directory: project)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: project, workspaceRoot: project))
        let capture = PointRequestSnapshot(requestID: "revision-request-" + unique, userID: "revision-user-" + unique,
            assistantID: answer, mode: .pointContext, recordedAt: Date(), sessionID: chat, projectRoot: project,
            prompt: "Edit the fixture source and documentation", materials: [], sources: [], omitted: 0)
        var sendInfo = MessageSendInfo(sentAt: capture.recordedAt)
        sendInfo.pointRequest = capture
        try #require(bridge.saveMessageReportingFailure(Message(id: capture.userID, role: .user,
            content: "Edit the fixture source and documentation", isFinished: true, sendInfo: sendInfo), sessionId: chat))
        for (id, text) in [(answer, "Recorded reply"), (other, "Another request"), (proposal, "Proposed only")] {
            try #require(bridge.saveMessageReportingFailure(Message(id: id, role: .assistant, content: text,
                isFinished: true), sessionId: chat))
        }
        let names = ["Sources/Hint.swift", "docs/Read me.md"], unrelated = "other.txt"
        try repo.commit(Dictionary(uniqueKeysWithValues: (names + [unrelated]).map { ($0, old) }))
        let emptyDetails = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: capture))
        let empty = try #require(emptyDetails.files)
        #expect(empty.rows.isEmpty && !empty.hasEarlierRecords && !empty.hasOmittedPaths)
        #expect(!Revision.canCompare(empty))
        #expect(await Revision.compare(empty) == nil)

        // These are actual writes in the unique synthetic repo. The existing
        // undo writer records the bytes; the request reader reads that SAME DB.
        let directory = URL(fileURLWithPath: project, isDirectory: true)
        for name in names {
            try undo.writeUTF8WithUndo(new, operation: "edit_file", fileURL: directory.appendingPathComponent(name),
                                       sessionId: chat, messageId: answer)
        }
        try undo.writeUTF8WithUndo(new, operation: "edit_file", fileURL: directory.appendingPathComponent(unrelated),
                                   sessionId: chat, messageId: other)
        try sql.execute("PRAGMA query_only = ON")
        let changes = sql.totalChanges
        let details = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: capture))
        let journal = try #require(details.files)
        try expectRecordedPaths(journal, names: names, assistantID: answer)
        #expect(Revision.canCompare(journal))
        let initialHead = try repo.run(["rev-parse", "HEAD"])
        let dirtyStatus = try repo.run(["status", "--porcelain"])
        let before = await Revision.compare(journal)
        #expect(before?.commit == initialHead && before?.paths == [])
        #expect(try repo.run(["status", "--porcelain"]) == dirtyStatus)
        #expect(try repo.run(["rev-parse", "HEAD"]) == initialHead)

        // Commit the exact files already written, without rewriting them.
        try repo.commit([:])
        let expectedHead = try repo.run(["rev-parse", "HEAD"])
        let status = try repo.run(["status", "--porcelain"])
        let after = await Revision.compare(journal)
        #expect(after?.commit == expectedHead && after?.paths.sorted() == names.sorted())
        #expect(after?.committedUTC.hasSuffix("Z") == true)
        #expect(try repo.run(["status", "--porcelain"]) == status)
        #expect(try repo.run(["rev-parse", "HEAD"]) == expectedHead)
        #expect(sql.totalChanges == changes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func isolatedUndoHome() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        let raw = environment["MYCODER_TEST_TMP"] ?? environment["TMPDIR"]
        let temporary = raw.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.temporaryDirectory
        let expected = temporary.appendingPathComponent("mycoder-tests/default-home", isDirectory: true)
        let home = ProjectDatabaseManager.defaultHomeDirectory
        try #require(home.standardizedFileURL == expected.standardizedFileURL)
        return home
    }

    private func expectRecordedPaths(_ journal: PassiveRecordedFileJournal, names: [String], assistantID: String) throws {
        #expect(journal.rows.map { $0.displayPath }.sorted() == names.sorted())
        #expect(!journal.hasEarlierRecords && !journal.hasOmittedPaths)
        let source = try #require(journal.rows.first { $0.displayPath == names[0] })
        let documentation = try #require(journal.rows.first { $0.displayPath == names[1] })
        #expect(source.fileCategory == .source && documentation.fileCategory == .documentation)
        for row in journal.rows {
            #expect(row.operation == .edit && row.sourceRole == .assistant)
            #expect(row.messageID?.utf8.elementsEqual(assistantID.utf8) == true)
            #expect(row.storedUndoFlag == true && row.recordedUTC?.hasSuffix("Z") == true)
            #expect(row.change?.before == PassiveRecordedFileChange.blobID(Data(old.utf8)))
            #expect(row.change?.after == PassiveRecordedFileChange.blobID(Data(new.utf8)))
        }
    }

    private func row(_ id: Int64, _ path: String, before: String? = nil, after: String? = nil, creation: Bool = false,
                     utc: String? = "2002-01-01T00:00:00Z", source: String? = "answer", canUndo: Bool = true) -> Row {
        let change = PassiveRecordedFileChange(
            before: PassiveRecordedFileChange.blobID(creation ? nil : Data((before ?? old).utf8)),
            after: PassiveRecordedFileChange.blobID(Data((after ?? new).utf8)))
        return Row(id: id, operation: creation ? .write : .edit, displayPath: path,
                   recordedUTC: utc, messageID: source, sourceRole: .assistant, storedUndoFlag: canUndo, change: change)
    }

    private struct Repository {
        let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try run(["init", "-b", "main", "--object-format=sha1"])
        }

        @discardableResult
        func run(_ arguments: [String]) throws -> String {
            try GitRepository.run(["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false",
                                   "-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + arguments,
                                  in: root.path)
        }

        func write(_ contents: String, at relativePath: String) throws {
            let file = root.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: file, atomically: true, encoding: .utf8)
        }

        func commit(_ changes: [String: String]) throws {
            for (path, contents) in changes { try write(contents, at: path) }
            try run(["add", "."])
            try run(["commit", "-m", "Synthetic edit"])
        }

        func journal(_ rows: [Row], hasEarlierRecords: Bool = false,
                     hasOmittedPaths: Bool = false) throws -> PassiveRecordedFileJournal {
            let generation = try #require(DatabaseManager.createInMemory().startupReadReceipt)
            let scope = try #require(PassiveRecordedFileJournalScope(sessionID: "a", projectRoot: root.path, workspaceRoot: root.path))
            return PassiveRecordedFileJournal(scope: scope, generation: generation, rows: rows,
                                              hasEarlierRecords: hasEarlierRecords, hasOmittedPaths: hasOmittedPaths)
        }

        func dispose() { try? FileManager.default.removeItem(at: root) }
    }
}
