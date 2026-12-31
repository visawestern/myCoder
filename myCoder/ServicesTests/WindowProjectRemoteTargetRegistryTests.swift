import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage

@Suite("Window-owned passive remote metadata registry")
struct WindowProjectRemoteTargetRegistryTests {
    private func bridge() -> DatabaseBridge {
        DatabaseBridge(db: .createInMemory(), projectHomeDirectory: URL(fileURLWithPath: "/synthetic-remote-editor"))
    }

    private func seed(_ bridge: DatabaseBridge, entry: ProjectRegistryEntry, stableID: String) throws {
        try bridge.db.insertProject(id: entry.id, name: entry.name, path: entry.path, stableId: stableID)
    }

    private func row(_ bridge: DatabaseBridge, entry: ProjectRegistryEntry) throws -> WindowProjectRemoteTargetSettingsRow {
        try #require(WindowProjectRemoteTargetSettingsRow.load(database: bridge).first {
            $0.entry.path.utf8.elementsEqual(entry.path.utf8)
        })
    }

    private func input(root: String = "/srv/original") throws -> ProjectRemoteTargetEditorInput {
        let pin = try #require(ProjectRemoteTargetFingerprint.render(Data(repeating: 5, count: 32)))
        return try #require(ProjectRemoteTargetEditorDraft(host: "synthetic.example", login: "fixture", port: "22",
            remoteRoot: root, fingerprint: pin).validated())
    }

    @Test("Two windows with same path and stable ID cannot edit each other's records")
    func separateManagers() throws {
        let a = bridge(), b = bridge()
        let entry = ProjectRegistryEntry(path: "/synthetic/project", name: "Same-looking project")
        try seed(a, entry: entry, stableID: "same-stable")
        try seed(b, entry: entry, stableID: "same-stable")
        let first = try WindowProjectRemoteTargetRegistry(row: try row(a, entry: entry), database: a)
        let second = try WindowProjectRemoteTargetRegistry(row: try row(b, entry: entry), database: b)
        let one = try first.add(input())
        let two = try second.add(input(root: "/srv/foreign"))
        #expect(first.projectRoot == entry.path && second.projectRoot == entry.path)
        #expect(try first.page().records == [one])
        #expect(try second.page().records == [two])
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try first.replace(two, input: input()) }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try second.revoke(one) }
        #expect(try first.page().records == [one])
        #expect(try second.page().records == [two])
    }

    @Test("Different project visits on one manager and same-project new revisions never accept foreign or stale rows")
    func sameManager() throws {
        let owner = bridge()
        let a = ProjectRegistryEntry(path: "/synthetic/a", name: "A")
        let b = ProjectRegistryEntry(path: "/synthetic/b", name: "B")
        try seed(owner, entry: a, stableID: "a")
        try seed(owner, entry: b, stableID: "b")
        let first = try WindowProjectRemoteTargetRegistry(row: try row(owner, entry: a), database: owner)
        let second = try WindowProjectRemoteTargetRegistry(row: try row(owner, entry: b), database: owner)
        let one = try first.add(input())
        let two = try second.add(input())
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try second.replace(one, input: input()) }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try first.revoke(two) }
        let revised = try first.replace(one, input: input(root: "/srv/revised"))
        #expect(revised.target.id == one.target.id && revised.target.revision == 2)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try first.revoke(one) }
        try first.revoke(revised)
        #expect(try first.page().records.isEmpty)
        #expect(try second.page().records == [two])
    }

    @Test("A real SQLite write refusal yields only presentation-safe unavailable category")
    func safeFailure() throws {
        let owner = bridge()
        let entry = ProjectRegistryEntry(path: "/synthetic/refused", name: "Synthetic")
        try seed(owner, entry: entry, stableID: "refused")
        let registry = try WindowProjectRemoteTargetRegistry(row: try row(owner, entry: entry), database: owner)
        let sql = try #require(owner.db.db)
        try sql.execute("PRAGMA query_only=ON")
        #expect(throws: ProjectRemoteTargetRegistryFailure.unavailable) { _ = try registry.add(input()) }
        try sql.execute("PRAGMA query_only=OFF")
        #expect(try registry.page().records.isEmpty)
    }

    @Test("Archived, unavailable and reset owners refuse; old editor never recaptures after replacement")
    func unavailableAndReset() throws {
        let owner = bridge()
        let entry = ProjectRegistryEntry(path: "/synthetic/reset", name: "Original")
        #expect(WindowProjectRemoteTargetSettingsRow.load(database: owner).isEmpty)
        try seed(owner, entry: entry, stableID: "old")
        let sql = try #require(owner.db.db)
        try sql.run("UPDATE main.projects SET archived_at=1 WHERE id=?", entry.id)
        let archived = try row(owner, entry: entry)
        #expect(archived.entry.isArchived)
        #expect(throws: ProjectRemoteTargetRegistryFailure.unavailable) {
            _ = try WindowProjectRemoteTargetRegistry(row: archived, database: owner)
        }
        try sql.run("UPDATE main.projects SET archived_at=NULL WHERE id=?", entry.id)
        let displayed = try row(owner, entry: entry)
        let editor = try WindowProjectRemoteTargetRegistry(row: displayed, database: owner)
        _ = try editor.add(input())
        try owner.db.reset()
        try seed(owner, entry: entry, stableID: "new")
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try editor.page() }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { _ = try editor.add(input()) }
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try WindowProjectRemoteTargetRegistry(row: displayed, database: owner)
        }
        let fresh = try WindowProjectRemoteTargetRegistry(row: try row(owner, entry: entry), database: owner)
        #expect(try fresh.page().records.isEmpty)
    }

    @Test("Original displayed settings row cannot open a same-path replacement before the very first click")
    func staleDisplayedRow() throws {
        let owner = bridge(), foreign = bridge()
        let entry = ProjectRegistryEntry(path: "/synthetic/recreated", name: "Same-looking project")
        try seed(owner, entry: entry, stableID: "original")
        try seed(foreign, entry: entry, stableID: "original")
        let original = try row(owner, entry: entry)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try WindowProjectRemoteTargetRegistry(row: original, database: foreign)
        }
        let secondBridge = DatabaseBridge(db: owner.db,
            projectHomeDirectory: URL(fileURLWithPath: "/synthetic-other-window"))
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try WindowProjectRemoteTargetRegistry(row: original, database: secondBridge)
        }
        let ownSecondRow = try row(secondBridge, entry: entry)
        let secondEditor = try WindowProjectRemoteTargetRegistry(row: ownSecondRow, database: secondBridge)
        #expect(try secondEditor.page().records.isEmpty)
        let sql = try #require(owner.db.db)
        let createdAt = try #require(try sql.scalar("SELECT created_at FROM main.projects WHERE id=?", entry.id) as? Int64)
        let generation = try #require(owner.db.startupReadReceipt)
        try sql.run("DELETE FROM main.projects WHERE id=?", entry.id)
        try seed(owner, entry: entry, stableID: "replacement")
        #expect(owner.db.startupReadReceipt == generation)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try WindowProjectRemoteTargetRegistry(row: original, database: owner)
        }
        let replacement = try WindowProjectRemoteTargetRegistry(row: try row(owner, entry: entry), database: owner)
        let saved = try replacement.add(input())
        #expect(try replacement.page().records == [saved])
        // Restore literally identical prior stable ID and creation timestamp, still a new row.
        try sql.run("DELETE FROM main.projects WHERE id=?", entry.id)
        try seed(owner, entry: entry, stableID: "original")
        try sql.run("UPDATE main.projects SET created_at=? WHERE id=?", createdAt, entry.id)
        #expect(owner.db.startupReadReceipt == generation)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try WindowProjectRemoteTargetRegistry(row: original, database: owner)
        }
        let recreated = try WindowProjectRemoteTargetRegistry(row: try row(owner, entry: entry), database: owner)
        #expect(try recreated.page().records.isEmpty)
        let onlyFresh = try recreated.add(input(root: "/srv/fresh"))
        #expect(try recreated.page().records == [onlyFresh])
    }

    @Test("Invalid passive schema preserves ordinary Admin project rows and admits no replacement metadata editor")
    func fallbackOnInvalidSchema() throws {
        let owner = bridge()
        let original = ProjectRegistryEntry(path: "/synthetic/fallback-original", name: "Original project")
        let other = ProjectRegistryEntry(path: "/synthetic/fallback-other", name: "Other project")
        try seed(owner, entry: original, stableID: "original-fallback")
        try seed(owner, entry: other, stableID: "other-fallback")
        let currentRow = try row(owner, entry: original)
        let current = try WindowProjectRemoteTargetRegistry(row: currentRow, database: owner)
        let stored = try current.add(input())
        let sql = try #require(owner.db.db)
        try sql.execute("DROP TRIGGER project_remote_target_project_update")
        let before = sql.totalChanges
        let cookie = try sql.scalar("PRAGMA schema_version") as? Int64
        #expect(throws: ProjectRemoteTargetRegistryFailure.unavailable) {
            _ = try owner.db.projectRemoteTargetSettingsProjects()
        }
        let fallback = WindowProjectRemoteTargetSettingsRow.load(database: owner)
        #expect(fallback.count == 2)
        #expect(Set(fallback.map(\.id)) == [Data(original.id.utf8), Data(other.id.utf8)])
        #expect(Set(fallback.map { $0.entry.name }) == [original.name, other.name])
        for displayed in fallback {
            #expect(throws: ProjectRemoteTargetRegistryFailure.unavailable) {
                _ = try WindowProjectRemoteTargetRegistry(row: displayed, database: owner)
            }
        }
        #expect(throws: ProjectRemoteTargetRegistryFailure.unavailable) { _ = try current.page() }
        #expect(try sql.scalar("SELECT COUNT(*) FROM project_remote_target WHERE id=? AND state='recorded'", stored.target.id.uuidString) as? Int64 == 1)
        #expect(sql.totalChanges == before)
        #expect(try sql.scalar("PRAGMA schema_version") as? Int64 == cookie)
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name='project_remote_target_project_update'") as? Int64 == 0)
    }

    @Test("Canonically equal display names retain byte-distinct settings row identities and original owners")
    func exactRowIDs() throws {
        let owner = bridge()
        let composed = "/synthetic/caf\u{00E9}"
        let decomposed = "/synthetic/cafe\u{0301}"
        let firstID = Data(composed.utf8), secondID = Data(decomposed.utf8)
        try #require(composed == decomposed && firstID != secondID)
        try owner.db.insertProject(id: composed, name: "Composed", path: composed, stableId: "composed")
        try owner.db.insertProject(id: decomposed, name: "Decomposed", path: decomposed, stableId: "decomposed")
        let rows = WindowProjectRemoteTargetSettingsRow.load(database: owner)
        #expect(rows.count == 2 && Set(rows.map(\.id)) == [firstID, secondID])
        let first = try #require(rows.first { $0.id == firstID })
        let second = try #require(rows.first { $0.id == secondID })
        #expect(first.entry.name == "Composed" && second.entry.name == "Decomposed")
        var saved: [ManagedProjectRemoteTargetRecord] = []
        for row in [first, second] {
            if Data(row.entry.path.utf8) == row.id && Data(row.entry.id.utf8) == row.id {
                let editor = try WindowProjectRemoteTargetRegistry(row: row, database: owner)
                #expect(Data(editor.projectRoot.utf8) == row.id)
                let record = try editor.add(input())
                #expect(try editor.page().records == [record])
                saved.append(record)
            } else {
                // A platform-specific display normalization must refuse the
                // affected row instead of silently addressing the sibling.
                #expect(throws: ProjectRemoteTargetRegistryFailure.unavailable) {
                    _ = try WindowProjectRemoteTargetRegistry(row: row, database: owner)
                }
            }
        }
        if saved.count == 2 {
            let a = try WindowProjectRemoteTargetRegistry(row: first, database: owner)
            let b = try WindowProjectRemoteTargetRegistry(row: second, database: owner)
            #expect(try a.page().records == [saved[0]])
            #expect(try b.page().records == [saved[1]])
            #expect(throws: ProjectRemoteTargetRegistryFailure.stale) { try a.revoke(saved[1]) }
        }
    }
}
