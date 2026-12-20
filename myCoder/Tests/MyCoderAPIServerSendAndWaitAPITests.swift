import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI

/// Покрытие `MyCoderAPIServer+SendAndWait` (POST /api/send-and-wait): guard'ы
/// (message is required — битое тело/нет ключа/не String; app not ready),
/// happy-path «ответ ассистента готов» (tail из 4 сообщений), ветка видимой
/// ошибки (OpenCode Zen error:), ветка таймаута (нет готового ответа) и
/// контракт isRealAnswer (статус-маркеры не завершают тур).
///
/// Локальный сервер без слушающего сокета и отдельная БД в памяти на каждый запрос.
@MainActor
extension MyCoderAPIServerBrowserAPITests {

    private var sendWaitServer: MyCoderAPIServer { MyCoderAPIServer() }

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

    /// История существует до отправки. Только обработчик отправки может дописать
    /// новый ответ или ошибку. При nil оставляем последней записью старый ответ.
    private func sendWithReply(
        _ reply: String?,
        finished: Bool = true,
        previous: String = "Понял задачу, начинаю.",
        timeout: Int = 1
    ) async -> [String: Any] {
        let state = BrowserAPIHarness.makeAppState()
        let server = sendWaitServer
        server.appStateProvider = { state }
        let chatID = state.createStandaloneSession(title: "send-and-wait \(UUID().uuidString)").id
        let bridge = state.databaseBridge
        bridge.saveMessage(Message(role: .user, content: "привет", isFinished: true), sessionId: chatID)
        bridge.saveMessage(Message(role: .assistant, content: previous, isFinished: true), sessionId: chatID)
        let question = "перейди на App.swift"
        let body = sendWaitBody(["message": question, "chatId": chatID, "timeoutSec": timeout])
        let response = await confirmation("Запрос передан один раз") { received in
            let center = NotificationCenter.default
            let token = center.addObserver(forName: .apiSendRequested, object: nil, queue: nil) { note in
                guard note.userInfo?["chatId"] as? String == chatID,
                      note.userInfo?["message"] as? String == question else { return }
                received()
                guard let reply else { return }
                // dispatchAPISend публикует уведомление синхронно на MainActor.
                MainActor.assumeIsolated {
                    let db = state.databaseBridge
                    db.saveMessage(Message(role: .user, content: question, isFinished: true), sessionId: chatID)
                    db.saveMessage(Message(role: .assistant, content: reply, isFinished: finished), sessionId: chatID)
                }
            }
            defer { center.removeObserver(token) }
            return await server.handleSendAndWait(body: body)
        }
        let payload = json(response)
        #expect(payload["chatId"] as? String == chatID)
        return payload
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
        let server = sendWaitServer
        server.appStateProvider = { nil }
        #expect(errorText(await server.handleSendAndWait(body: #"{"message":"hi"}"#)) == "app not ready")
    }

    // MARK: - happy path

    @Test("sendAndWait: готовый реальный ответ — status answered + tail")
    func sendAndWaitAnswered() async throws {
        let payload = await sendWithReply("Готово: файл переписан.", timeout: 10)
        #expect(payload["error"] == nil)
        #expect(payload["status"] as? String == "answered")
        // tail — последние 4 сообщения, контент урезан 2000 символов.
        let tail = payload["messages"] as? [[String: Any]]
        #expect(tail?.count == 4)
        #expect((tail?.last?["content"] as? String ?? "") == "Готово: файл переписан.")
        #expect(tail?.last?["isFinished"] as? Bool == true)
        // роли сериализуются в user/assistant.
        #expect((tail?.first?["role"] as? String ?? "") == "user")
    }

    @Test("sendAndWait: старый ответ или ошибка не завершают новый запрос",
          arguments: ["Старый ответ ассистента", "OpenCode Zen error: previous failure"])
    func sendAndWaitIgnoresPreviousReply(previous: String) async {
        let payload = await sendWithReply(nil, previous: previous)
        #expect(payload["status"] as? String == "timeout")
        #expect(payload["messages"] == nil)
        #expect(payload["error"] == nil)
    }

    @Test("sendAndWait: непустой НЕ готовый ответ — ждём таймаута (isFinished=false)")
    func sendAndWaitUnfinishedIsNotAnswer() async throws {
        let payload = await sendWithReply("еще думаю…", finished: false)
        #expect(payload["status"] as? String == "timeout")
        #expect((payload["note"] as? String ?? "").contains("no finished assistant message"))
    }

    @Test("sendAndWait: статус-маркер вместо ответа — isRealAnswer=false → таймаут")
    func sendAndWaitStatusMarkerIsNotAnswer() async throws {
        let payload = await sendWithReply("Thinking… (analyzing the codebase)")
        #expect(payload["status"] as? String == "timeout")
    }

    // MARK: - error path

    @Test("sendAndWait: видимая ошибка вендора — status error + текст")
    func sendAndWaitVendorError() async throws {
        let payload = await sendWithReply("OpenCode Zen error: rate limited", timeout: 10)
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
            let payload = await sendWithReply(content, timeout: 10)
            #expect(payload["status"] as? String == "error")
            #expect((payload["error"] as? String ?? "").hasPrefix(prefix))
        }
    }

    @Test("sendAndWait: без chatId — standalone-сессия создаётся, таймаут честный")
    func sendAndWaitCreatesSessionWithoutChatId() async throws {
        let state = BrowserAPIHarness.makeAppState()
        let server = sendWaitServer
        server.appStateProvider = { state }
        // БЕЗ chatId: resolveSendTargets создаёт persisted standalone-чат;
        // сообщений в нём нет → таймаут. timeoutSec=1 → одна итерация (~1.5с).
        let payload = json(await server.handleSendAndWait(
            body: sendWaitBody(["message": "новый чат", "timeoutSec": 1]))
        )
        #expect(payload["status"] as? String == "timeout")
        #expect(payload["chatId"] is String && !(payload["chatId"] as? String ?? "").isEmpty)
    }
}
