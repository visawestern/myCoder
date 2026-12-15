import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// A sub-agent chat is driven by its parent agent: the user may read it but
/// never send into it. The rule is enforced on every send path, so it is
/// tested here once, deterministically.
@Suite("Subagent chat access")
struct SubagentChatAccessLogicTests {

    private func session(_ id: String, parent: String? = nil) -> ChatSession {
        ChatSession(id: id, title: "Chat \(id)", directory: "/tmp/p", parentSessionID: parent)
    }

    @Test("a root chat stays writable")
    func rootChatIsWritable() {
        #expect(!SubagentChatAccessLogic.isReadOnly(session("root")))
        #expect(SubagentChatAccessLogic.canCompose(session("root")))
    }

    @Test("a sub-agent chat is read-only")
    func childChatIsReadOnly() {
        #expect(SubagentChatAccessLogic.isReadOnly(session("child", parent: "root")))
        #expect(!SubagentChatAccessLogic.canCompose(session("child", parent: "root")))
    }

    @Test("the start screen (no chat) stays writable")
    func noChatIsWritable() {
        #expect(SubagentChatAccessLogic.canCompose(nil))
        #expect(!SubagentChatAccessLogic.isReadOnly(nil))
    }

    @Test("ownership comes from the session itself, not the loaded parent")
    func orphanChildIsStillReadOnly() {
        // The parent may not be loaded in memory; the child still carries
        // its parent id.
        let orphan = session("orphan", parent: "gone")
        #expect(SubagentChatAccessLogic.isReadOnly(orphan))
    }
}
