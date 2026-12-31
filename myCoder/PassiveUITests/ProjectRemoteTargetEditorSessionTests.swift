import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Passive project remote editor session", .serialized, .timeLimit(.minutes(1)))
struct ProjectRemoteTargetEditorSessionTests {
    private func fixture() throws -> (DatabaseBridge, ProjectRegistryEntry, ProjectRemoteTargetEditorSession) {
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: URL(fileURLWithPath: "/synthetic-remote-editor"))
        let entry = ProjectRegistryEntry(path: "/synthetic/metadata-editor", name: "Synthetic project")
        try bridge.db.insertProject(id: entry.id, name: entry.name, path: entry.path, stableId: "synthetic-editor")
        let original = try row(bridge, entry: entry)
        return (bridge, entry, .init(row: original, database: bridge, language: .english))
    }

    private func row(_ bridge: DatabaseBridge, entry: ProjectRegistryEntry) throws -> WindowProjectRemoteTargetSettingsRow {
        try #require(WindowProjectRemoteTargetSettingsRow.load(database: bridge).first {
            $0.entry.path.utf8.elementsEqual(entry.path.utf8)
        })
    }

    private func draft(root: String = "/srv/first") throws -> ProjectRemoteTargetEditorDraft {
        let pin = try #require(ProjectRemoteTargetFingerprint.render(Data(repeating: 4, count: 32)))
        return .init(host: "fixture.example", login: "fixture", port: "22", remoteRoot: root, fingerprint: pin)
    }

    @Test("Explicit add/edit/save and confirmed removal mutate only captured synthetic metadata")
    func editorActions() async throws {
        let (bridge, entry, session) = try fixture()
        await session.firstPage()
        #expect(session.canModify && session.page?.records.isEmpty == true)
        session.beginAdd()
        #expect(session.formVisible)
        let addID = try #require(session.formID)
        await session.save(id: addID)
        #expect(session.failure == .invalidInput && session.formVisible)
        session.draft = try draft()
        await session.save(id: addID)
        let initial = try #require(session.page?.records.first)
        #expect(!session.formVisible && initial.target.revision == 1)
        session.beginEdit(initial)
        let editID = try #require(session.formID)
        session.draft = try draft(root: "/srv/revised")
        await session.save(id: addID)
        #expect(session.editing == initial)
        await session.save(id: editID)
        let revised = try #require(session.page?.records.first)
        #expect(revised.target.id == initial.target.id && revised.target.revision == 2)
        session.requestRevoke(revised)
        #expect(session.pendingRevoke == revised)
        let cancelledProposal = try #require(session.revokeID)
        session.cancelRevoke(id: cancelledProposal)
        #expect(session.page?.records == [revised] && session.pendingRevoke == nil)
        session.requestRevoke(revised)
        let currentProposal = try #require(session.revokeID)
        await session.confirmRevoke(id: cancelledProposal)
        #expect(session.pendingRevoke == revised && session.page?.records == [revised])
        await session.confirmRevoke(id: currentProposal)
        #expect(session.page?.records.isEmpty == true && session.pendingRevoke == nil)
        let check = try WindowProjectRemoteTargetRegistry(row: try row(bridge, entry: entry), database: bridge)
        #expect(try check.page().records.isEmpty)
    }

    @Test("Same-looking replacement project cannot receive draft save from a stale editor")
    func staleEditor() async throws {
        let (bridge, entry, session) = try fixture()
        await session.firstPage()
        session.beginAdd()
        let formID = try #require(session.formID)
        session.draft = try draft()
        try bridge.db.reset()
        try bridge.db.insertProject(id: entry.id, name: entry.name, path: entry.path, stableId: "replacement")
        await session.save(id: formID)
        #expect(session.requiresReopen && session.failure == .stale && !session.canInteract)
        #expect(session.page == nil)
        let check = try WindowProjectRemoteTargetRegistry(row: try row(bridge, entry: entry), database: bridge)
        #expect(try check.page().records.isEmpty)
    }

    @Test("Delayed Admin row click refuses the recreated project and a newly displayed row works")
    func staleDisplayedRow() async throws {
        let (bridge, entry, _) = try fixture()
        let original = try row(bridge, entry: entry)
        try bridge.db.reset()
        try bridge.db.insertProject(id: entry.id, name: entry.name, path: entry.path, stableId: "replacement")
        let stale = ProjectRemoteTargetEditorSession(row: original, database: bridge, language: .english)
        await stale.firstPage()
        #expect(stale.requiresReopen && stale.failure == .stale && !stale.canInteract)
        #expect(stale.page == nil)
        let fresh = ProjectRemoteTargetEditorSession(row: try row(bridge, entry: entry), database: bridge, language: .english)
        await fresh.firstPage()
        #expect(fresh.canModify && fresh.page?.records.isEmpty == true)
    }

    @Test("Actual bounded editor Next and First preserve order, disable paging during edit, and retire stale owner")
    func nextPageAndFirst() async throws {
        let (bridge, entry, session) = try fixture()
        let editor = try WindowProjectRemoteTargetRegistry(row: try row(bridge, entry: entry), database: bridge)
        var ids: [UUID] = []
        for index in 0..<53 {
            let input = try #require(try draft(root: "/srv/page-\(index)").validated())
            ids.append(try editor.add(input).target.id)
        }
        let sorted = ids.sorted { $0.uuidString < $1.uuidString }
        await session.firstPage()
        let first = try #require(session.page)
        #expect(first.records.map(\.target.id) == Array(sorted.prefix(50)))
        try #require(first.nextCursor != nil && session.canPage)
        // The actual session guard must not admit paging behind an open form.
        session.beginAdd()
        let form = try #require(session.formID)
        #expect(!session.canPage)
        await session.nextPage()
        #expect(session.page == first && session.formID == form)
        session.cancelForm(id: form)
        await session.nextPage()
        let last = try #require(session.page)
        #expect(last.records.map(\.target.id) == Array(sorted.suffix(3)))
        #expect(last.nextCursor == nil)
        await session.nextPage()
        #expect(session.page == last && session.failure == nil)
        await session.firstPage()
        #expect(session.page == first)
        // A subsequent project identity mutation retires the original page visit.
        // No refresh by path and no disclosure from the newly registered project.
        try bridge.db.insertProject(id: "/synthetic/other-page", name: "Other page", path: "/synthetic/other-page", stableId: "other-page")
        await session.nextPage()
        #expect(session.requiresReopen && session.failure == .stale && session.page == nil)
        let fresh = try WindowProjectRemoteTargetRegistry(row: try row(bridge, entry: entry), database: bridge)
        #expect(try fresh.page().records.map(\.target.id) == Array(sorted.prefix(50)))
    }

    @Test("Closing or passing another editor's row cannot invoke hidden metadata mutations")
    func staleCallbacks() async throws {
        let (bridge, entry, session) = try fixture()
        let other = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: URL(fileURLWithPath: "/synthetic-foreign-editor"))
        try other.db.insertProject(id: entry.id, name: entry.name, path: entry.path, stableId: "foreign")
        let foreignEditor = try WindowProjectRemoteTargetRegistry(row: try row(other, entry: entry), database: other)
        let foreignDraft = try draft()
        let foreignInput = try #require(foreignDraft.validated())
        let foreign = try foreignEditor.add(foreignInput)
        await session.firstPage()
        session.beginEdit(foreign)
        session.requestRevoke(foreign)
        #expect(!session.formVisible && session.pendingRevoke == nil)
        session.beginAdd()
        let formID = try #require(session.formID)
        session.draft = try draft()
        session.close()
        await session.save(id: formID)
        let check = try WindowProjectRemoteTargetRegistry(row: try row(bridge, entry: entry), database: bridge)
        #expect(try check.page().records.isEmpty)
        #expect(try foreignEditor.page().records == [foreign])
    }
}
