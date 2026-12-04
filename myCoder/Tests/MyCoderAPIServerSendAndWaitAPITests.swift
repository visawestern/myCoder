import Foundation
import Testing
@testable import myCoder

/// Покрытие `MyCoderAPIServer+SendAndWait` (POST /api/send-and-wait): guard'ы
/// (message is required — битое тело/нет ключа/не String; app not ready),
/// happy-path «ответ ассистента готов» (tail из 4 сообщений), ветка видимой
/// ошибки (OpenCode Zen error:), ветка таймаута (нет готового ответа) и
/// контракт isRealAnswer (статус-маркеры не завершают тур).
///
/// Часть общего suite браузерного API: `DatabaseBridge.shared` — синглтон
/// реальной (тест-изолированной) БД, сериализация убирает гонки сидов.
@MainActor
extension MyCoderAPIServerBrowserAPITests {

    private var sendWaitServer: MyCoderAPIServer { MyCoderAPIServer.shared }

    private func json(_ response: String) -> [String: Any] {
        BrowserAPIHarness.json(response)
    }

    private func errorText(_ response: String) -> String {
        json(response)["error"] as? String ?? ""
    }

    private func sendWaitBody(_ dict: [String: Any]) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: dict)) ?? Data(),
               encoding: .utf8) ?? ""
    }

    /// Чистая сессия в изолированной тестовой БД + seed сообщений.
    /// Возвращает состояние и id сессии (он же chatId в теле запроса).
    /// Состояние обязано быть тем же, что попадёт в `__myCoderAppState`:
    /// у каждого AppState своя изолированная БД.
    @discardableResult
    private func seedSession(messages: [(id: String, role: MessageRole, content: String, finished: Bool)]) throws -> (state: AppState, chatId: String) {
        let state = BrowserAPIHarness.makeAppState()
        let session = state.createStandaloneSession(title: "send-and-wait \(UUID().uuidString)")
        for m in messages {
            var msg = Message(id: m.id, role: m.role, content: m.content)
            msg.isFinished = m.finished
            // БД состояния изолирована (см. BrowserAPIHarness.makeAppState).
            state.databaseBridge.saveMessage(msg, sessionId: session.id)
        }
        return (state, session.id)
    }

    // MARK: - guards

    @Test("sendAndWait: message required (битое тело/нет ключа/не String)")
    func sendAndWaitMessageRequired() async throws {
        #expect(errorText(await sendWaitServer.handleSendAndWait(body: "not-json")) == "message is required")
        #expect(errorText(await sendWaitServer.handleSendAndWait(body: "{}")) == "message is required")
        #expect(errorText(await sendWaitServer.handleSendAndWait(body: #"{"message":42}"#)) == "message is required")
    }

    @Test("sendAndWait: без AppState — app not ready")
    func sendAndWaitNeedsAppState() async throws {
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await sendWaitServer.handleSendAndWait(body: #"{"message":"hi"}"#)
        }) == "app not ready")
    }

    // MARK: - happy path

    @Test("sendAndWait: готовый реальный ответ — status answered + tail")
    func sendAndWaitAnswered() async throws {
        let seeded = try seedSession(messages: [
            ("sw-u1", .user, "привет", true),
            ("sw-a1", .assistant, "Понял задачу, начинаю.", true),
            ("sw-a2", .assistant, "Готово: файл переписан.", true)
        ])
        let state = seeded.state
        __myCoderAppState = state
        let payload = json(await sendWaitServer.handleSendAndWait(
            body: sendWaitBody(["message": "перейди на App.swift", "chatId": seeded.chatId, "timeoutSec": 10]))
        )
        #expect(payload["error"] == nil)
        #expect(payload["status"] as? String == "answered")
        #expect(payload["chatId"] as? String == seeded.chatId)
        // tail — последние 4 сообщения, контент урезан 2000 символов.
        let tail = payload["messages"] as? [[String: Any]]
        #expect(tail?.count == 3)
        #expect((tail?.last?["content"] as? String ?? "") == "Готово: файл переписан.")
        #expect(tail?.last?["isFinished"] as? Bool == true)
        // роли сериализуются в user/assistant.
        #expect((tail?.first?["role"] as? String ?? "") == "user")
    }

    @Test("sendAndWait: непустой НЕ готовый ответ — ждём таймаута (isFinished=false)")
    func sendAndWaitUnfinishedIsNotAnswer() async throws {
        let seeded = try seedSession(messages: [
            ("sw-u2", .user, "сделай", true),
            ("sw-part", .assistant, "еще думаю…", false)
        ])
        let state = seeded.state
        __myCoderAppState = state
        let payload = json(await sendWaitServer.handleSendAndWait(
            body: sendWaitBody(["message": "делай", "chatId": seeded.chatId, "timeoutSec": 1]))
        )
        #expect(payload["status"] as? String == "timeout")
        #expect((payload["note"] as? String ?? "").contains("no finished assistant message"))
    }

    @Test("sendAndWait: статус-маркер вместо ответа — isRealAnswer=false → таймаут")
    func sendAndWaitStatusMarkerIsNotAnswer() async throws {
        let seeded = try seedSession(messages: [
            ("sw-u3", .user, "иди", true),
            ("sw-think", .assistant, "Thinking… (analyzing the codebase)", true) // маркер статуса, не ответ
        ])
        let state = seeded.state
        __myCoderAppState = state
        let payload = json(await sendWaitServer.handleSendAndWait(
            body: sendWaitBody(["message": "иди", "chatId": seeded.chatId, "timeoutSec": 1]))
        )
        #expect(payload["status"] as? String == "timeout")
    }

    // MARK: - error path

    @Test("sendAndWait: видимая ошибка вендора — status error + текст")
    func sendAndWaitVendorError() async throws {
        let seeded = try seedSession(messages: [
            ("sw-u4", .user, "спроси", true),
            ("sw-err", .assistant, "OpenCode Zen error: rate limited", true)
        ])
        let state = seeded.state
        __myCoderAppState = state
        let payload = json(await sendWaitServer.handleSendAndWait(
            body: sendWaitBody(["message": "спроси", "chatId": seeded.chatId, "timeoutSec": 10]))
        )
        #expect(payload["status"] as? String == "error")
        #expect((payload["error"] as? String ?? "") == "OpenCode Zen error: rate limited")
        // error-ответ несёт последние 2 сообщения.
        let tail = payload["messages"] as? [[String: Any]]
        #expect(tail?.count == 2)
    }

    @Test("sendAndWait: error-ветка — префиксы «Web chat was not sent» и «Web provider error:»")
    func sendAndWaitWebErrorPrefixes() async throws {
        for (prefix, content) in [
            ("Web chat was not sent", "Web chat was not sent: no tab"),
            ("Web provider error:", "Web provider error: 502")
        ] {
            let seeded = try seedSession(messages: [
                ("sw-u-\(prefix.hashValue)", .user, "спроси", true),
                ("sw-e-\(prefix.hashValue)", .assistant, content, true)
            ])
            let state = seeded.state
            __myCoderAppState = state
            let payload = json(await sendWaitServer.handleSendAndWait(
                body: sendWaitBody(["message": "спроси", "chatId": seeded.chatId, "timeoutSec": 10]))
            )
            #expect(payload["status"] as? String == "error")
            #expect((payload["error"] as? String ?? "").hasPrefix(prefix))
        }
    }

    @Test("sendAndWait: без chatId — standalone-сессия создаётся, таймаут честный")
    func sendAndWaitCreatesSessionWithoutChatId() async throws {
        let state = BrowserAPIHarness.makeAppState()
        __myCoderAppState = state
        // БЕЗ chatId: resolveSendTargets создаёт persisted standalone-чат;
        // сообщений в нём нет → таймаут. timeoutSec=1 → одна итерация (~1.5с).
        let payload = json(await sendWaitServer.handleSendAndWait(
            body: sendWaitBody(["message": "новый чат", "timeoutSec": 1]))
        )
        #expect(payload["status"] as? String == "timeout")
        #expect(payload["chatId"] is String && !(payload["chatId"] as? String ?? "").isEmpty)
    }
}