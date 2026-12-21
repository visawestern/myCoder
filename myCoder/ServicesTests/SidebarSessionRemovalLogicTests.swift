import Foundation
import Testing
import SQLite
import MyCoderStorageTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Deleting a chat used to touch only `sessions`, while the sidebar tree
/// renders its own per-project/project-less caches. The deleted chat stayed in
/// the list and opened an empty chat when clicked (user report 2026-10-29).
@MainActor
@Suite("Удаление чата из боковой панели")
struct SidebarSessionRemovalLogicTests {

    @Test("Удалённый чат исчезает из плоского списка")
    func removesFromFlatList() {
        let sessions = [
            ChatSession(id: "keep", title: "Keep"),
            ChatSession(id: "gone", title: "Gone")
        ]
        let result = SidebarSessionRemovalLogic.removing(id: "gone", from: sessions)
        #expect(result.map(\.id) == ["keep"])
    }

    @Test("Удалённый чат исчезает из кешей всех проектов")
    func removesFromProjectCaches() {
        let caches: [String: [ChatSession]] = [
            "p1": [ChatSession(id: "gone", title: "Gone")],
            "p2": [
                ChatSession(id: "keep", title: "Keep"),
                ChatSession(id: "gone", title: "Gone")
            ]
        ]
        let result = SidebarSessionRemovalLogic.removing(id: "gone", from: caches)
        #expect(result["p1"]?.isEmpty == true)
        #expect(result["p2"]?.map(\.id) == ["keep"])
    }

    @Test("Строка без чата в памяти и без записи в БД удаляется как устаревшая")
    func staleRowIsRemoved() {
        #expect(
            SessionSelectionGuardLogic.decision(
                sessionIsInMemory: false,
                sessionExistsInStore: false
            ) == .removeStaleRow
        )
    }

    @Test("Чат из кеша другого проекта остаётся доступным")
    func persistedSessionProceeds() {
        #expect(
            SessionSelectionGuardLogic.decision(
                sessionIsInMemory: false,
                sessionExistsInStore: true
            ) == .proceed
        )
        #expect(
            SessionSelectionGuardLogic.decision(
                sessionIsInMemory: true,
                sessionExistsInStore: false
            ) == .proceed
        )
    }

    @Test("A cached row keeps its availability state across a real file-backed SQLite lock")
    func lockIsNotDeletion() throws {
        let scratch = try TestDatabaseScratch.directory("sidebar-selection-lock")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let path = scratch.appendingPathComponent("selection.sqlite").path
        let manager = DatabaseManager(inMemory: true)
        let database = try Connection(path)
        let backup = try #require(manager.db).backup(usingConnection: database)
        try backup.step()
        backup.finish()
        manager.db = database
        defer { manager.db = nil }
        database.busyTimeout = 0
        _ = try database.scalar("PRAGMA journal_mode = DELETE")

        let chat = "cached"
        let standalone = ChatSession.standaloneProjectKey
        try manager.insertSession(id: chat, projectId: standalone, title: "Retained", directory: standalone)
        let bridge = DatabaseBridge(db: manager, projectHomeDirectory: scratch)
        let locker = try Connection(path)
        try locker.transaction(.exclusive) {
            // The old boolean sidebar API translated this actual read failure to deletion.
            #expect(!bridge.sessionExists(id: chat))
            #expect(bridge.sessionExistence(id: chat) == nil)
            #expect(SessionSelectionGuardLogic.decision(
                sessionIsInMemory: false, sessionExistsInStore: bridge.sessionExistence(id: chat)
            ) == .storageUnavailable)
        }
        #expect(SessionSelectionGuardLogic.decision(
            sessionIsInMemory: false, sessionExistsInStore: bridge.sessionExistence(id: chat)
        ) == .proceed)
        let deleted = try manager.deleteSession(id: chat)
        try #require(deleted)
        #expect(SessionSelectionGuardLogic.decision(
            sessionIsInMemory: false, sessionExistsInStore: bridge.sessionExistence(id: chat)
        ) == .removeStaleRow)
    }

    @Test("A live row still avoids a database read")
    func currentInMemoryChatIsIndependentOfStorage() {
        var attempted = false
        func lookup() -> Bool? {
            attempted = true
            return nil
        }
        let decision = SessionSelectionGuardLogic.decision(sessionIsInMemory: true, sessionExistsInStore: lookup())
        #expect(decision == .proceed)
        #expect(!attempted)
    }

}
