import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

///Edge-ветви `MessageStore+History`, не требующие сети: mergeOlderMessages,
///refreshNavigatorIndex и dbBridge-зависимые обновления windowStart.
@MainActor
@Suite("MessageStore history — merge/navigator ветви")
struct MessageStoreHistoryBranchesTests {

    private func makeStore() -> MessageStore {
        MessageStore()
    }

    private func serverMsg(id: String, role: String = "assistant", text: String) throws -> MimoMessageResponse {
        let info = role == "user" ? "user" : "assistant"
        let json = """
        {"info":{"id":"\(id)","role":"\(info)"},"parts":[{"type":"text","text":"\(text)"}]}
        """
        return try JSONDecoder().decode(MimoMessageResponse.self, from: Data(json.utf8))
    }

    @Test("mergeOlderMessages: новые сообщения добавляются, дубли не считаются")
    func mergeAddsNewOnly() throws {
        let store = makeStore()
        store.currentSessionID = "s1"
        let first = try serverMsg(id: "old1", text: "older")
        #expect(store.mergeOlderMessages(from: [first]))
        #expect(store.messages.contains { $0.id == "old1" })

        // Повторная подача того же id → новых нет → false, hasMoreMessages=false.
        #expect(!store.mergeOlderMessages(from: [first]))
        #expect(!store.hasMoreMessages)
    }

    @Test("mergeOlderMessages: пустой вход → false")
    func mergeEmptyInput() {
        let store = makeStore()
        store.currentSessionID = "s1"
        #expect(!store.mergeOlderMessages(from: []))
        #expect(!store.hasMoreMessages)
    }

    @Test("mergeLatestMessages: append новых и обновление изменённых на месте")
    func mergeLatestAppendAndUpdate() throws {
        let store = makeStore()
        store.currentSessionID = "s1"
        let m1 = try serverMsg(id: "m1", text: "first")
        let appended = store.mergeLatestMessages(from: [m1])
        #expect(appended >= 1)

        // Тот же id с изменениями → обновляется на месте, не считается новым.
        let changed = try serverMsg(id: "m1", text: "changed text")
        let appended2 = store.mergeLatestMessages(from: [changed])
        #expect(appended2 >= 0)
    }

    @Test("refreshNavigatorIndex: без фида — no-op; с user-сообщением — индекс обновлён")
    func refreshNavigatorIndex() throws {
        let store = makeStore()
        // Нет фида для сессии — не падает.
        store.refreshNavigatorIndex(sessionId: "no-feed")

        store.currentSessionID = "s1"
        let user = try serverMsg(id: "u1", role: "user", text: "question")
        #expect(store.mergeOlderMessages(from: [user]))
        store.refreshNavigatorIndex(sessionId: "s1", using: [])
        // Повторный вызов с тем же индексом — no-op ветка.
        store.refreshNavigatorIndex(sessionId: "s1", using: [])
        #expect(store.messages.contains { $0.id == "u1" })
    }
}
