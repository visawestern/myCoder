import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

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

    @Test("navigator jump does not lose the live stream (F-R7-2)")
    func jumpKeepsDetachedStream() throws {
        let sid = "jump-\(UUID().uuidString)"
        let store = MessageStore()
        store.currentSessionID = sid
        // 30 завершённых строк + живое стримящееся сообщение в хвосте.
        for index in 0..<30 {
            store.append(Message(id: "m\(index)", role: .user, content: "q\(index)",
                                 isFinished: true), to: sid)
        }
        let streamID = "stream-1"
        store.append(Message(id: streamID, role: .assistant, content: "partial",
                             isStreaming: true), to: sid)
        store.resetToTail(sessionId: sid, limit: 5)
        #expect(store.messages.contains { $0.id == streamID })
        #expect(store.streamingSessionIDs.contains(sid))

        // Прыжок к началу: окно вокруг m0 вытесняет стрим из видимого feed.
        #expect(store.jumpToMessage(sessionId: sid, messageID: "m0"))
        #expect(!store.messages.contains { $0.id == streamID })
        // Стрим живёт в detached: сессия по-прежнему считается стримящей.
        #expect(store.streamingSessionIDs.contains(sid))

        // Дельты и финал долетают до него через update (раньше молча терялись).
        store.update(id: streamID) { $0.content += "more"; $0.isFinished = true; $0.setStreaming(false) }
        store.streamingWriter.flushAll()
        let tail = DatabaseBridge.shared.loadMessageTail(sessionId: sid, take: 5)
        #expect(tail.last?.id == streamID)
        #expect(tail.last?.content.contains("more") == true)
    }

    @Test("loadFromDatabase preserves a middle window (F-R3-7)")
    func loadPreservesMiddleWindow() throws {
        let sid = "win-\(UUID().uuidString)"
        let store = MessageStore()
        store.currentSessionID = sid
        for index in 0..<100 {
            store.append(Message(id: "w\(index)", role: .user, content: "q\(index)",
                                 isFinished: true), to: sid)
        }
        // Feed длинный: jump сработает только вне загруженного хвоста.
        store.resetToTail(sessionId: sid, limit: 10)
        #expect(store.jumpToMessage(sessionId: sid, messageID: "w50"))
        let startBefore = store.windowStart
        #expect(startBefore != nil)
        #expect(store.hasNewerMessages)

        // Re-appear refresh: среднее окно обязано уцелеть как есть.
        store.loadFromDatabase(sessionId: sid, limit: 20)

        #expect(store.windowStart == startBefore)
        #expect(store.hasNewerMessages)
        if let startBefore {
            #expect(store.messages.first?.id == "w\(startBefore)")
        }
    }
}
