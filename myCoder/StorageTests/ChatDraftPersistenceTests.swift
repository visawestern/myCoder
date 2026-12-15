import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Черновик чата в БД: текст и вложения переживают «перезапуск» (новый
/// менеджер на той же файловой БД), очистка убирает оба поля.
@Suite("Chat draft persistence — DB roundtrip")
struct ChatDraftPersistenceTests {

    @Test("текст и вложения сохраняются и читаются обратно")
    func roundTripInMemory() throws {
        let manager = DatabaseManager.createInMemory()
        try manager.insertSession(id: "s1", projectId: "/tmp/p", title: "T", directory: "/tmp/p")
        let attachments = "{\"v\":1,\"images\":[],\"files\":[]}"
        try manager.setSessionDraft(sessionId: "s1", text: "привет", attachmentsJSON: attachments)
        let draft = try manager.getSessionDraft(sessionId: "s1")
        #expect(draft.text == "привет")
        #expect(draft.attachmentsJSON == attachments)
    }

    @Test("черновик для несуществующей сессии не создаёт ghost-строку (F-R5-10)")
    func draftWithoutSessionIsDropped() throws {
        let manager = DatabaseManager.createInMemory()
        try manager.setSessionDraft(sessionId: "brand-new", text: "первый текст", attachmentsJSON: nil)
        #expect(try manager.getSessionDraft(sessionId: "brand-new").text == nil)
        #expect(try manager.getAllSessionsAcrossProjects().isEmpty)
    }

    @Test("очистка убирает и текст, и вложения")
    func clearRemovesBoth() throws {
        let manager = DatabaseManager.createInMemory()
        try manager.insertSession(id: "s2", projectId: "/tmp/p", title: "T", directory: "/tmp/p")
        try manager.setSessionDraft(sessionId: "s2", text: "x", attachmentsJSON: "{}")
        try manager.setSessionDraft(sessionId: "s2", text: nil, attachmentsJSON: nil)
        let draft = try manager.getSessionDraft(sessionId: "s2")
        #expect(draft.text == nil)
        #expect(draft.attachmentsJSON == nil)
    }

    @Test("несуществующая сессия даёт пустой черновик, а не ошибку")
    func missingSessionIsEmpty() throws {
        let manager = DatabaseManager.createInMemory()
        let draft = try manager.getSessionDraft(sessionId: "nope")
        #expect(draft.text == nil)
        #expect(draft.attachmentsJSON == nil)
    }

    @Test("draft write after session deletion does not resurrect it (F-R5-10)")
    func draftAfterDeleteDoesNotResurrect() throws {
        let manager = DatabaseManager.createInMemory()
        try manager.insertSession(id: "s1", projectId: "/tmp/p", title: "Real", directory: "/tmp/p")
        #expect(try manager.deleteSession(id: "s1"))
        try manager.setSessionDraft(sessionId: "s1", text: "zombie", attachmentsJSON: nil)
        #expect(try manager.getAllSessionsAcrossProjects().isEmpty)
        #expect(try manager.getSessionDraft(sessionId: "s1").text == nil)
    }
}
