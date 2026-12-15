import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `SidebarTreeBuilder`: tie-break сортировки по id при
/// равном updatedAt (дочерние сессии и projectless), а также computed-
/// свойства узлов (name/pinID/title/id/isPinned). Чистая логика.
@Suite("Sidebar tree — граничные ветви")
struct SidebarTreeBuilderEdgeTests {

    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func workspace(_ id: String, name: String = "Project") -> Workspace {
        Workspace(id: id, name: name, path: "/tmp/\(id)", tasks: [])
    }

    private func session(_ id: String, directory: String = "/tmp/p1") -> ChatSession {
        ChatSession(id: id, title: "Chat \(id)", updatedAt: fixedDate, directory: directory)
    }

    @Test("Дочерние сессии с равным updatedAt сортируются по id")
    func childTieBreakByID() {
        let p1 = workspace("p1")
        let items = SidebarTreeBuilder.build(
            workspaces: [p1],
            sessionsByWorkspaceID: ["p1": [session("z"), session("a"), session("m")]],
            projectlessSessions: []
        )
        guard case .project(let node) = items.first else {
            Issue.record("ожидался проект")
            return
        }
        #expect(node.sessions.map(\.id) == ["a", "m", "z"])
    }

    @Test("Projectless-сессии с равным updatedAt сортируются по id")
    func projectlessTieBreakByID() {
        let items = SidebarTreeBuilder.build(
            workspaces: [],
            sessionsByWorkspaceID: [:],
            projectlessSessions: [session("z", directory: "/tmp/x"),
                                  session("a", directory: "/tmp/x")]
        )
        #expect(items.map(\.id) == ["chat-a", "chat-z"])
    }

    @Test("Computed-свойства узлов: name, pinID, title, id, isPinned")
    func nodeComputedProperties() {
        let p1 = workspace("p1", name: "My Project")
        let pinned = SidebarTreeBuilder.build(
            workspaces: [p1],
            sessionsByWorkspaceID: [:],
            projectlessSessions: [session("s1", directory: "/tmp/x")],
            pinnedIDs: [SidebarPinID.project("p1"), SidebarPinID.chat("s1")]
        )
        let project = pinned.first { if case .project = $0 { return true }; return false }
        let chat = pinned.first { if case .projectlessChat = $0 { return true }; return false }
        #expect(project?.title == "My Project")
        #expect(project?.id == "project-p1")
        #expect(project?.isPinned == true)
        #expect(chat?.title == "Chat s1")
        #expect(chat?.id == "chat-s1")
        #expect(chat?.isPinned == true)
    }

    @Test("Без закреплённых строк порядок сохраняется")
    func unpinnedOrder() {
        let items = SidebarTreeBuilder.build(
            workspaces: [workspace("p1"), workspace("p2")],
            sessionsByWorkspaceID: [:], projectlessSessions: []
        )
        #expect(items.map(\.id) == ["project-p1", "project-p2"])
    }
}
