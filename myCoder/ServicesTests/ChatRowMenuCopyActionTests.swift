import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Sidebar chat row menu: copy the represented chat ID")
struct ChatRowMenuCopyActionTests {
    @Test("Project row shows one copy action and forwards the raw session ID only when chosen")
    func projectCopyUsesSessionIdentity() {
        let id = "ses-project-cafe\u{0301}-🌱"
        let session = ChatSession(id: id, title: "Displayed project title",
                                  directory: "/fixture/board", providerID: "unrelated-provider")
        let menu = ChatRowMenuLogic.items(hasFinderTarget: true, hasNewTask: true, canPin: false)
        let copy = ChatRowMenuCopyAction.project(session)
        var writes: [[UInt8]] = []

        #expect(menu.filter { $0 == .copyID }.count == 1)
        #expect(copy.title(language: .english) == "Copy chat ID")
        #expect(writes.isEmpty)
        copy.perform { writes.append(Array($0.utf8)) }
        #expect(writes == [Array(id.utf8)])
    }

    @Test("Standalone row copies its own opaque row ID instead of a display or persistence surrogate")
    func projectlessCopyUsesRowIdentity() {
        let id = "local-чат-42"
        let embedded = ChatSession(id: "embedded-record", title: "Different title",
                                   directory: ChatSession.standaloneProjectKey)
        let node = SidebarProjectlessChatNode(
            id: id, title: "Displayed local title", session: embedded, children: [], isPinned: true
        )
        let menu = ChatRowMenuLogic.items(hasFinderTarget: false, hasNewTask: false, canPin: true)
        let copy = ChatRowMenuCopyAction.projectless(node)
        let projectCopy = ChatRowMenuCopyAction.project(embedded)
        var writes: [String] = []

        #expect(menu.filter { $0 == .copyID }.count == 1)
        #expect(copy.title(language: .english) == "Copy chat ID")
        #expect(copy.title(language: .russian) == projectCopy.title(language: .russian))
        #expect(copy.title(language: .russian) == "Копировать ID чата")
        #expect(writes.isEmpty)
        projectCopy.perform { writes.append($0) }
        copy.perform { writes.append($0) }
        #expect(writes == [embedded.id, id])
        #expect(!writes.contains(node.pinID))
        #expect(!writes.contains(node.title))
    }
}
