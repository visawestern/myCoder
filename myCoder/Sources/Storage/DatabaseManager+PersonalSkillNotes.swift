import Foundation
import SQLite

/// A personal note is never an installed skill or a reviewed catalog edition.
package struct PersonalSkillNoteSummary: Equatable, Identifiable, Sendable {
    package let id: Int64
    package let stableID: UUID
    package let revision: Int64
    package let title: String
}

package struct PersonalSkillNotePage: Sendable {
    package let summaries: [PersonalSkillNoteSummary]
    package let nextBeforeID: Int64?
}

package struct PersonalSkillNote: Sendable {
    package let summary: PersonalSkillNoteSummary
    package let text: String
    package let origin: PersonalSkillNoteOrigin?
}

/// Immutable origin of an explicitly made personal copy. Local note edits never
/// turn into changes to the reviewed guide or into claims of review of the copy.
package struct PersonalSkillNoteOrigin: Codable, Sendable {
    package let editionID: Int64
    package let guideID: String
    package let versionLabel: String
    package let sourceOrigin: String
    package let sourceLocator: String
    package let sourceRevision: String
    package let originalSHA256: String
    package let licenseID: String
    package let licenseNotice: String
    package let authorDeclared: String?
    package let legalArtifacts: [PersonalSkillNoteLegalArtifact]
}

/// One required pinned legal artifact retained with its complete bytes and exact source.
package struct PersonalSkillNoteLegalArtifact: Codable, Sendable {
    package let id: String
    package let kind: String
    package let licenseID: String
    package let sourceRepo: String
    package let sourceCommit: String
    package let sourcePath: String
    package let sourceBlob: String
    package let sha256: String
    package let byteCount: Int
    package let text: String
}

package enum PersonalSkillNoteError: Error, Equatable {
    case unavailable, invalidInput, staleRecord
}

package struct PersonalSkillNoteInput: Sendable {
    package let title: String
    package let text: String

    /// - Input: explicitly entered title and literal note text.
    /// - Output: validated bounded local data suitable only for personal storage.
    /// - What: trims title padding, preserves body byte-for-byte, rejects invalid text.
    /// - Dependencies: shared local catalog text limits.
    package init?(title: String, text: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard VersionedSkillCatalogIdentity.validIdentifier(title, maxBytes: 256),
              VersionedSkillCatalogIdentity.validText(text, maxBytes: 32_768) else { return nil }
        self.title = title
        self.text = text
    }
}

enum PersonalSkillNoteSchema {
    /// - Input: the database's schema preparation connection.
    /// - Output: a dedicated table regardless of reviewed catalog state.
    /// - What: creates inert user-only rows; no catalog IDs, queues or tools share this namespace.
    /// - Dependencies: SQLite constraints and non-reusable row identities.
    static func ensure(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS main.personal_skill_note (
                note_id INTEGER PRIMARY KEY AUTOINCREMENT,
                stable_id TEXT NOT NULL UNIQUE COLLATE BINARY
                    CHECK(typeof(stable_id)='text' AND length(CAST(stable_id AS BLOB))=36),
                revision INTEGER NOT NULL DEFAULT 1 CHECK(typeof(revision)='integer' AND revision>0),
                title TEXT NOT NULL CHECK(typeof(title)='text' AND length(CAST(title AS BLOB)) BETWEEN 1 AND 256),
                title_search TEXT NOT NULL CHECK(typeof(title_search)='text' AND length(CAST(title_search AS BLOB)) BETWEEN 1 AND 1024),
                body_utf8 BLOB NOT NULL CHECK(typeof(body_utf8)='blob' AND length(body_utf8) BETWEEN 1 AND 32768),
                copy_origin BLOB CHECK(copy_origin IS NULL OR (typeof(copy_origin)='blob' AND length(copy_origin) BETWEEN 1 AND 65536))
            )
            """)
        try db.execute("""
            CREATE TRIGGER IF NOT EXISTS main.personal_skill_note_origin_immutable
            BEFORE UPDATE OF stable_id,copy_origin ON personal_skill_note BEGIN
                SELECT RAISE(ABORT,'immutable personal note origin');
            END
            """)
    }

    /// - Input: the prepared connection during its bounded startup check.
    /// - Output: no personal content is read at startup.
    /// - What: verifies the exact projection is available.
    /// - Dependencies: SQLite and the dedicated table.
    static func verify(on db: Connection) throws {
        _ = try db.prepare("SELECT note_id,CAST(stable_id AS BLOB),revision,title,title_search,body_utf8,copy_origin FROM main.personal_skill_note LIMIT 0")
    }
}

extension DatabaseManager {
    /// - Input: submitted literal title query, page boundary and generation receipt.
    /// - Output: at most twenty summaries and one possible continuation.
    /// - What: searches title metadata only; never allocates or reads a note body from SQLite.
    /// - Dependencies: exact connection and bound keyset queries.
    package func listPersonalSkillNotes(query: String, beforeID: Int64?,
                                       expectedGeneration: DatabaseStartupReadReceipt) throws -> PersonalSkillNotePage {
        let needle = Self.personalSkillSearchKey(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard VersionedSkillCatalogIdentity.validText(query, maxBytes: 256, allowEmpty: true),
              needle.utf8.count <= 1_024,
              beforeID.map({ $0 > 0 }) ?? true else { throw PersonalSkillNoteError.invalidInput }
        return try withPersonalSkillConnection(expectedGeneration) { db in
            let query = try db.prepare("""
                SELECT note_id,CAST(stable_id AS BLOB),revision,CAST(title AS BLOB)
                FROM main.personal_skill_note
                WHERE (? IS NULL OR note_id < ?) AND instr(title_search,?) > 0
                ORDER BY note_id DESC LIMIT 21
                """, beforeID, beforeID, needle)
            let rows = try SQLiteSafeQuery.rows(query).map(Self.decodePersonalSkillSummary)
            let page = Array(rows.prefix(20))
            return .init(summaries: page, nextBeforeID: rows.count > 20 ? page.last?.id : nil)
        }
    }

    /// - Input: exactly one explicitly selected note ID and edit revision.
    /// - Output: its exact bounded literal body; absence and stale revisions are rejected.
    /// - What: performs the only personal body read; never touches reviewed catalog bytes.
    /// - Dependencies: prepared connection and selected summary.
    package func readPersonalSkillNote(_ selected: PersonalSkillNoteSummary,
                                       expectedGeneration: DatabaseStartupReadReceipt) throws -> PersonalSkillNote {
        try withPersonalSkillConnection(expectedGeneration) { db in
            let rows = try SQLiteSafeQuery.rows(db.prepare("""
                SELECT note_id,CAST(stable_id AS BLOB),revision,CAST(title AS BLOB),body_utf8,copy_origin
                FROM main.personal_skill_note
                WHERE note_id=? AND stable_id=? COLLATE BINARY AND revision=? AND typeof(body_utf8)='blob'
                  AND length(body_utf8) BETWEEN 1 AND 32768
                  AND (copy_origin IS NULL OR (typeof(copy_origin)='blob' AND length(copy_origin) BETWEEN 1 AND 65536))
                LIMIT 1
                """, selected.id, selected.stableID.uuidString, selected.revision))
            guard let row = rows.first, row.count == 6 else { throw PersonalSkillNoteError.staleRecord }
            let summary = try Self.decodePersonalSkillSummary(Array(row.prefix(4)))
            guard summary == selected, summary.title.utf8.elementsEqual(selected.title.utf8),
                  let text = VersionedSkillSearchSQL.text(row[4]),
                  PersonalSkillNoteInput(title: summary.title, text: text) != nil
            else { throw PersonalSkillNoteError.staleRecord }
            let origin = try (row[5] as? Blob).map {
                try JSONDecoder().decode(PersonalSkillNoteOrigin.self, from: Data($0.bytes))
            }
            return .init(summary: summary, text: text, origin: origin)
        }
    }

    /// - Input: explicit save, optionally from an existing exact personal revision.
    /// - Output: no inferred success; the insertion or guarded update must commit.
    /// - What: never changes reviewed body, version, head, source, or index rows.
    /// - Dependencies: bound SQL and one immediate transaction.
    package func savePersonalSkillNote(_ input: PersonalSkillNoteInput, replacing prior: PersonalSkillNoteSummary?,
                                       expectedGeneration: DatabaseStartupReadReceipt) throws {
        let key = Self.personalSkillSearchKey(input.title)
        guard key.utf8.count <= 1_024 else { throw PersonalSkillNoteError.invalidInput }
        let body = Blob(bytes: Array(input.text.utf8))
        try withPersonalSkillConnection(expectedGeneration) { db in
            try db.transaction(.immediate) {
                if let prior {
                    guard prior.revision < Int64.max else { throw PersonalSkillNoteError.staleRecord }
                    try db.run("""
                        UPDATE main.personal_skill_note
                        SET revision=revision+1,title=?,title_search=?,body_utf8=?
                        WHERE note_id=? AND stable_id=? COLLATE BINARY AND revision=? AND title=? COLLATE BINARY
                        """, input.title, key, body, prior.id, prior.stableID.uuidString, prior.revision, prior.title)
                } else {
                    try db.run("INSERT INTO main.personal_skill_note(stable_id,title,title_search,body_utf8) VALUES (?,?,?,?)",
                               UUID().uuidString, input.title, key, body)
                }
                guard db.changes == 1 else { throw PersonalSkillNoteError.staleRecord }
                guard preparedReceipt(for: db) == expectedGeneration else { throw PersonalSkillNoteError.unavailable }
            }
        }
    }

    /// - Input: only the edition already explicitly disclosed in the library.
    /// - Output: a new private note, with immutable factually recorded source and rights.
    /// - What: rechecks the exact edition, digest and snapshot before copying literal bytes.
    ///   Does not select a reviewed head, attach anything to a chat or activate a skill.
    /// - Dependencies: bounded edition reader, legal pin bindings and prepared generation.
    package func saveExplicitPersonalSkillCopy(_ shown: VersionedSkillEditionBody) throws {
        guard let current = try readVersionedSkillEditionBody(guideID: shown.edition.guideID,
                editionID: shown.edition.editionID, expectedDigest: shown.bodySHA256,
                expectedGeneration: shown.generation), current.catalogRevision == shown.catalogRevision,
              current.markdown.utf8.elementsEqual(shown.markdown.utf8),
              current.edition.versionLabel.utf8.elementsEqual(shown.edition.versionLabel.utf8),
              current.edition.sourceOrigin.utf8.elementsEqual(shown.edition.sourceOrigin.utf8),
              current.edition.sourceLocator.utf8.elementsEqual(shown.edition.sourceLocator.utf8),
              current.edition.sourceRevision.utf8.elementsEqual(shown.edition.sourceRevision.utf8),
              current.edition.licenseID == shown.edition.licenseID, let license = current.edition.licenseID,
              let notice = current.licenseNotice, let shownNotice = shown.licenseNotice,
              notice.utf8.elementsEqual(shownNotice.utf8) else { throw PersonalSkillNoteError.staleRecord }
        guard let input = PersonalSkillNoteInput(title: current.edition.name, text: current.markdown) else {
            throw PersonalSkillNoteError.invalidInput
        }
        let legal = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: current).map { receipt in
            let source = receipt.descriptor
            return PersonalSkillNoteLegalArtifact(id: source.id, kind: source.kind.rawValue, licenseID: source.licenseID,
                sourceRepo: source.sourceRepo, sourceCommit: source.sourceCommit, sourcePath: source.sourcePath,
                sourceBlob: source.sourceBlob, sha256: source.sha256, byteCount: source.byteCount, text: receipt.text)
        }
        let origin = PersonalSkillNoteOrigin(editionID: current.edition.editionID, guideID: current.edition.guideID,
            versionLabel: current.edition.versionLabel, sourceOrigin: current.edition.sourceOrigin,
            sourceLocator: current.edition.sourceLocator, sourceRevision: current.edition.sourceRevision,
            originalSHA256: current.bodySHA256, licenseID: license, licenseNotice: notice,
            authorDeclared: current.edition.authorDeclared, legalArtifacts: legal)
        let preserved = try JSONEncoder().encode(origin)
        let key = Self.personalSkillSearchKey(input.title)
        guard preserved.count <= 65_536, key.utf8.count <= 1_024 else { throw PersonalSkillNoteError.invalidInput }
        try withPersonalSkillConnection(shown.generation) { db in
            try db.transaction(.immediate) {
                guard try VersionedSkillSearchSQL.revision(db) == current.catalogRevision else {
                    throw PersonalSkillNoteError.staleRecord
                }
                try db.run("""
                    INSERT INTO main.personal_skill_note(stable_id,title,title_search,body_utf8,copy_origin)
                    VALUES (?,?,?,?,?)
                    """, UUID().uuidString, input.title, key, Blob(bytes: Array(input.text.utf8)),
                         Blob(bytes: Array(preserved)))
                guard db.changes == 1 else { throw PersonalSkillNoteError.staleRecord }
                guard preparedReceipt(for: db) == shown.generation else { throw PersonalSkillNoteError.unavailable }
            }
        }
    }

    /// - Input: explicit confirmed deletion and the exact presented personal revision.
    /// - Output: only the selected row may be removed.
    /// - What: rejects stale or foreign targets, never deletes files, built-ins or settings.
    /// - Dependencies: prepared connection and compare-and-swap deletion.
    package func deletePersonalSkillNote(_ selected: PersonalSkillNoteSummary,
                                         expectedGeneration: DatabaseStartupReadReceipt) throws {
        try withPersonalSkillConnection(expectedGeneration) { db in
            try db.transaction(.immediate) {
                try db.run("""
                    DELETE FROM main.personal_skill_note
                    WHERE note_id=? AND stable_id=? COLLATE BINARY AND revision=? AND title=? COLLATE BINARY
                    """, selected.id, selected.stableID.uuidString, selected.revision, selected.title)
                guard db.changes == 1 else { throw PersonalSkillNoteError.staleRecord }
                guard preparedReceipt(for: db) == expectedGeneration else { throw PersonalSkillNoteError.unavailable }
            }
        }
    }

    /// - Input: exact prepared generation and bounded personal operation.
    /// - Output: an operation on that generation only.
    /// - What: serializes against disconnect/reopen, never treats a handle as sufficient proof.
    /// - Dependencies: DatabaseManager's lifecycle lock and connection receipt.
    private func withPersonalSkillConnection<Value>(_ expected: DatabaseStartupReadReceipt,
                                                     _ operation: (Connection) throws -> Value) throws -> Value {
        try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == expected else {
                throw PersonalSkillNoteError.unavailable
            }
            let result = try operation(connection)
            guard preparedReceipt(for: connection) == expected else { throw PersonalSkillNoteError.unavailable }
            return result
        }
    }

    /// - Input: fixed metadata-only row selected by the personal table reader.
    /// - Output: exact summary or a refusal on malformed data.
    /// - What: preserves valid UTF-8 without reading unrelated payloads.
    /// - Dependencies: bounded title and integer identity.
    private static func decodePersonalSkillSummary(_ row: [Binding?]) throws -> PersonalSkillNoteSummary {
        guard row.count == 4, let id = row[0] as? Int64, id > 0,
              let stable = VersionedSkillSearchSQL.text(row[1]), let stableID = UUID(uuidString: stable),
              stableID.uuidString.utf8.elementsEqual(stable.utf8),
              let revision = row[2] as? Int64, revision > 0,
              let title = VersionedSkillSearchSQL.text(row[3]),
              VersionedSkillCatalogIdentity.validIdentifier(title, maxBytes: 256)
        else { throw PersonalSkillNoteError.unavailable }
        return .init(id: id, stableID: stableID, revision: revision, title: title)
    }

    /// - Input: literal title or search term.
    /// - Output: deterministic case-folded text for literal matching.
    /// - What: original title remains untouched; '%' and '_' are ordinary characters.
    /// - Dependencies: Foundation case folding with fixed locale.
    private static func personalSkillSearchKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
