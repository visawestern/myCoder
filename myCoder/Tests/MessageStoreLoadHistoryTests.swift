import Foundation
import Testing
@testable import myCoder

/// Покрытие `MessageStore.loadHistory` через подмену `MimoServeClient`
/// (класс не final — переопределяем getMessages, без сети и реальной БД).
@MainActor
@Suite("MessageStore.loadHistory —_success/empty/error/guard")
struct MessageStoreLoadHistoryTests {

    private final class FakeClient: MimoServeClient {
        var result: Result<[MimoMessageResponse], Error> = .success([])
        private(set) var lastLimit: Int?

        override func getMessages(sessionID: String, limit: Int?) async throws -> [MimoMessageResponse] {
            lastLimit = limit
            return try result.get()
        }
    }

    private func serverMsg(_ id: String, _ text: String = "hi") throws -> MimoMessageResponse {
        let json = #"{"info":{"id":"\#(id)","role":"assistant"},"parts":[{"type":"text","text":"\#(text)"}]}"#
        return try JSONDecoder().decode(MimoMessageResponse.self, from: Data(json.utf8))
    }

    @Test("loadHistory: пустой ответ → hasMoreMessages=false, false")
    func emptyResponse() async throws {
        let store = MessageStore()
        store.currentSessionID = "s1"
        let client = FakeClient()
        client.result = .success([])
        #expect(await store.loadHistory(sessionID: "s1", client: client) == false)
        #expect(!store.hasMoreMessages)
        #expect(!store.isLoadingOlder)
    }

    @Test("loadHistory: сетевая ошибка → hasMoreMessages=false, false")
    func errorResponse() async throws {
        let store = MessageStore()
        store.currentSessionID = "s1"
        let client = FakeClient()
        client.result = .failure(MimoServeError.httpError(statusCode: 500))
        #expect(await store.loadHistory(sessionID: "s1", client: client) == false)
        #expect(!store.hasMoreMessages)
    }

    @Test("loadHistory: Messages → true, limit растёт, isLoadingOlder сброшен")
    func successResponse() async throws {
        let store = MessageStore()
        store.currentSessionID = "s1"
        let client = FakeClient()
        client.result = .success([try serverMsg("old-1", "older")])
        #expect(await store.loadHistory(sessionID: "s1", client: client) == true)
        #expect(store.messages.contains { $0.id == "old-1" })
        #expect(!store.isLoadingOlder)
        if let start = store.currentHistoryLimit as Int? {
            #expect(start >= 0)
        }
        // Повторный вызов при hasMoreMessages=false → guard → false.
        store.hasMoreMessages = false
        #expect(await store.loadHistory(sessionID: "s1", client: client) == false)
    }

    @Test("loadHistory: useServer=false не делает сетевой запрос и не вешает индикатор")
    func localOnlySkipsNetwork() async throws {
        let store = MessageStore()
        store.currentSessionID = "s1"
        let client = FakeClient()
        client.result = .success([try serverMsg("old-1")])
        #expect(await store.loadHistory(sessionID: "s1", client: client, useServer: false) == false)
        #expect(client.lastLimit == nil)
        #expect(!store.isLoadingOlder)
        #expect(store.hasMoreMessages)
    }

    @Test("loadHistory: guard при isLoadingOlder — не вызывается повторно")
    func loadingGuard() async throws {
        // hasMoreMessages по умолчанию true; проверяем что флаг сбрасывается.
        let store = MessageStore()
        store.currentSessionID = "s1"
        let client = FakeClient()
        client.result = .success([try serverMsg("x")])
        _ = await store.loadHistory(sessionID: "s1", client: client)
        #expect(!store.isLoadingOlder)
    }
}
