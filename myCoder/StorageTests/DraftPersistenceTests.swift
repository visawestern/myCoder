import Foundation
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

/// Text drafts persist across connection lifetimes and stay scoped to their
/// sessions. Each test owns its SQLite file and never uses the process database.
@Suite("Text draft persistence — isolated SQLite")
struct DraftPersistenceTests {
    @Test("Editing a draft keeps the latest text after reopening SQLite")
    func draftIsSavedWhenTextChanges() throws {
        try withDatabase { db, url in
            let id = "draft-test-session"
            try insertSession(id, in: db, at: url)
            try db.setSessionDraftText(sessionId: id, text: "first draft")
            let edited = "This is my unsent message — привет"
            try db.setSessionDraftText(sessionId: id, text: edited)
            db.disconnectForReset()

            let reopened = DatabaseManager(preparingAt: url)
            defer { reopened.disconnectForReset() }
            #expect(try reopened.getSessionDraftText(sessionId: id) == edited)
        }
    }

    @Test("Clearing the draft on send leaves the session intact")
    func draftIsClearedOnSend() throws {
        try withDatabase { db, url in
            let id = "draft-clear-session"
            try insertSession(id, in: db, at: url)
            try db.setSessionDraftText(sessionId: id, text: "to be cleared")
            try #require(try db.getSessionDraftText(sessionId: id) == "to be cleared")

            try db.setSessionDraftText(sessionId: id, text: nil)

            #expect(try db.getSessionDraftText(sessionId: id) == nil)
            #expect(try db.hasSession(id: id))
        }
    }

    @Test("Switching sessions preserves separate drafts")
    func draftSurvivesSessionSwitch() throws {
        try withDatabase { db, url in
            try insertSession("session-A", in: db, at: url)
            try insertSession("session-B", in: db, at: url)
            try db.setSessionDraftText(sessionId: "session-A", text: "draft A")
            try db.setSessionDraftText(sessionId: "session-B", text: "draft B")

            #expect(try db.getSessionDraftText(sessionId: "session-B") == "draft B")
            #expect(try db.getSessionDraftText(sessionId: "session-A") == "draft A")
        }
    }

    @Test("An existing new session starts without a draft")
    func draftIsEmptyByDefault() throws {
        try withDatabase { db, url in
            let id = "fresh-session"
            try insertSession(id, in: db, at: url)
            try #require(try db.hasSession(id: id))
            #expect(try db.getSessionDraftText(sessionId: id) == nil)
            #expect(try db.getSessionDraftText(sessionId: "unknown-session") == nil)
        }
    }

    /// - Input: a test body.
    /// - Output: test assertions; the SQLite connection and files are released.
    /// - What: gives each case a separate database and its explicit reopen URL.
    /// - Dependencies: `TestDatabaseScratch`, `DatabaseManager`.
    private func withDatabase(_ body: (DatabaseManager, URL) throws -> Void) throws {
        let root = try TestDatabaseScratch.directory("draft-persistence")
        defer { TestDatabaseScratch.cleanup(root) }
        let url = root.appendingPathComponent("drafts.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try #require(db.db != nil)
        try body(db, url)
    }

    /// - Input: session ID, database and explicit SQLite URL.
    /// - Output: a session in the fixture project.
    /// - What: both project ID and directory are private to the fixture.
    /// - Dependencies: `DatabaseManager.insertSession`.
    private func insertSession(_ id: String, in db: DatabaseManager, at url: URL) throws {
        let project = url.deletingLastPathComponent().path
        try db.insertSession(id: id, projectId: project, title: id, directory: project)
    }
}
