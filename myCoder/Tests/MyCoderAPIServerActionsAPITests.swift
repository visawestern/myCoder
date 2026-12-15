import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Покрытие `MyCoderAPIServer+Actions`: хендлеры действий (`handleAction` —
/// успех/ошибка/guard'ы), выбор (`handleSelect`), чтение состояния
/// (`handleState`, `providersInfo` с web-провайдерами, `chatsInfo`,
/// `messagesInfo` — с сессией и без), `resolveSendTargets` (все ветки:
/// chatId → materialize, workspace → project-сессия, иначе standalone;
/// provider/model echo), `jsonResponse`/`notFound`.
///
/// Часть общего suite браузерного API: `__myCoderAppState` — process-wide
/// глобал, общий `.serialized`-suite убирает гонки между API-тестами.
@MainActor
extension MyCoderAPIServerBrowserAPITests {

    private var actionsServer: MyCoderAPIServer { MyCoderAPIServer.shared }

    private func json(_ response: String) -> [String: Any] {
        BrowserAPIHarness.json(response)
    }

    private func errorText(_ response: String) -> String {
        json(response)["error"] as? String ?? ""
    }

    // MARK: - helpers

    /// Изолированное состояние с live-окружением: без сети и с выключенными
    /// тяжёлыми стадиями (единая политика для действий-API).
    private func actionsState() -> AppState {
        let state = BrowserAPIHarness.makeAppState()
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        return state
    }

    private func tempProjectRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    // MARK: - handleActions / handleCursorDebug

    @Test("actions: каталог действий — count + actions в JSON")
    func actionsCatalog() async throws {
        let payload = json(await actionsServer.handleActions())
        #expect(payload["error"] == nil)
        #expect(payload["count"] is Int)
        #expect(payload["actions"] is [Any])
    }

    @Test("actions: cursor debug — снапшот диагностики курсора (headless-safe)")
    func actionsCursorDebug() async throws {
        // Найденный тестом прод-баг: NSApp IUO ронял раннер. Теперь
        // снапшот честно отвечает (пустой список окон в headless).
        let payload = json(await actionsServer.handleCursorDebug())
        #expect(payload["error"] == nil)
        #expect(payload["mouse"] != nil || payload["cursor"] != nil || payload["windows"] is [Any])
    }

    // MARK: - handleAction

    @Test("actions: POST /api/action — session.new выполняется (ok true)")
    func actionPerformSuccess() async throws {
        let state = actionsState()
        __myCoderAppState = state
        let payload = json(await actionsServer.handleAction(
            body: #"{"action":"session.new","params":{"title":"Action chat"}}"#))
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["action"] as? String == "session.new")
        #expect(payload["result"] is [String: Any])
        // Побочный эффект: сессия создана.
        #expect(state.sessions.contains { $0.title.contains("Action chat") })
    }

    @Test("actions: неизвестное действие — ok false с ошибкой")
    func actionPerformUnknown() async throws {
        __myCoderAppState = actionsState()
        let payload = json(await actionsServer.handleAction(
            body: #"{"action":"no.such.action"}"#))
        #expect(payload["ok"] as? Bool == false)
        #expect(payload["action"] as? String == "no.such.action")
        #expect(!(payload["error"] as? String ?? "").isEmpty)
    }

    @Test("actions: guard'ы — без state и без action")
    func actionGuards() async throws {
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await actionsServer.handleAction(body: #"{"action":"session.new"}"#)
        }) == "app not ready")
        __myCoderAppState = actionsState()
        #expect(errorText(await actionsServer.handleAction(body: "{}")) == "action is required")
        #expect(errorText(await actionsServer.handleAction(body: #"{"action":""}"#)) == "action is required")
        #expect(errorText(await actionsServer.handleAction(body: "not-json")) == "action is required")
    }

    // MARK: - providersInfo / handleState

    @Test("actions: providers — web-провайдер из store попадает в список")
    func providersInfoWithWeb() async throws {
        defer { BrowserAPIHarness.clearProviders() }
        BrowserAPIHarness.seedProviders([WebProviderConfig(id: "p1", vendor: .kimi, displayName: "Kimi Actions")])
        __myCoderAppState = actionsState()
        let info = await actionsServer.providersInfo()
        #expect(info["error"] == nil)
        let providers = info["providers"] as? [[String: Any]] ?? []
        #expect(providers.contains { $0["id"] as? String == "web:p1" })
        let row = try #require(providers.first { $0["id"] as? String == "web:p1" })
        #expect(row["name"] as? String == "Kimi Actions")
        #expect(row["vendor"] is String)
    }

    @Test("actions: providers без state — app not ready")
    func providersInfoGuard() async throws {
        let info = await BrowserAPIHarness.withoutAppState {
            await actionsServer.providersInfo()
        }
        #expect(info["error"] as? String == "app not ready")
    }

    @Test("actions: state — снапшот маршрутизатора (с state и без)")
    func stateSnapshot() async throws {
        __myCoderAppState = actionsState()
        let payload = json(await actionsServer.handleState())
        #expect(payload["error"] == nil)
        #expect(payload["sessions"] is [Any] || payload["selectedSessionId"] is String || !payload.keys.isEmpty)
        let guardPayload = json(await BrowserAPIHarness.withoutAppState {
            await actionsServer.handleState()
        })
        #expect(guardPayload["error"] as? String == "app not ready")
    }

    // MARK: - chatsInfo / messagesInfo

    @Test("actions: chats — сессии и выбранная (guard без state)")
    func chatsInfoWithSession() async throws {
        let state = actionsState()
        let session = state.createStandaloneSession(title: "Actions chat")
        __myCoderAppState = state
        let body = await actionsServer.chatsInfo()
        #expect(body["error"] == nil)
        let sessions = body["sessions"] as? [[String: Any]] ?? []
        #expect(sessions.contains { $0["id"] as? String == session.id })
        #expect(body["selectedSessionId"] is String)

        let guardBody = await BrowserAPIHarness.withoutAppState {
            await actionsServer.chatsInfo()
        }
        #expect(guardBody["error"] as? String == "app not ready")
    }

    @Test("actions: messages — с выбранной сессией и без (пустой список)")
    func messagesInfoPaths() async throws {
        let state = actionsState()
        let session = state.createStandaloneSession(title: "Messages chat")
        // БД состояния изолирована (см. BrowserAPIHarness.makeAppState) —
        // пишем в неё же, иначе сообщение не попадёт в выборку сессии.
        state.databaseBridge.saveMessage(
            Message(id: "act-m1", role: .assistant, content: "ответ", isFinished: true),
            sessionId: session.id)
        state.selectedSession = session
        __myCoderAppState = state

        let body = await actionsServer.messagesInfo()
        #expect(body["error"] == nil)
        let messages = body["messages"] as? [[String: Any]] ?? []
        #expect(messages.contains { ($0["content"] as? String ?? "").contains("ответ") })

        // Без выбранной сессии — пустой список (guard ветка).
        state.selectedSession = nil
        let empty = await actionsServer.messagesInfo()
        #expect((empty["messages"] as? [Any])?.isEmpty == true)

        let guardBody = await BrowserAPIHarness.withoutAppState {
            await actionsServer.messagesInfo()
        }
        #expect(guardBody["error"] as? String == "app not ready")
    }

    // MARK: - handleSelect

    @Test("actions: select — provider/model/chat применяются (guard без state/тела)")
    func selectApplies() async throws {
        let state = actionsState()
        let session = state.createStandaloneSession(title: "Select chat")
        __myCoderAppState = state
        let payload = json(await actionsServer.handleSelect(
            body: #"{"chatId":"\#(session.id)","providerId":"","modelId":""}"#))
        #expect(payload["error"] == nil)
        #expect(payload["status"] as? String == "selected")
        #expect(state.selectedSession?.id == session.id)

        // Пустые providerId/modelId не трогают выбор (пустая строка —
        // falsy для кастов в guard'ах ниже по стеку не важно, apply — no-op).
        let noop = json(await actionsServer.handleSelect(body: #"{"providerId":"nope"}"#))
        #expect(noop["status"] as? String == "selected")

        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await actionsServer.handleSelect(body: #"{"chatId":"x"}"#)
        }) == "invalid body or app not ready")
        __myCoderAppState = state
        #expect(errorText(await actionsServer.handleSelect(body: "not-json")) == "invalid body or app not ready")
    }

    // MARK: - resolveSendTargets

    @Test("actions: изолированный сервер не видит и не мутирует глобальный AppState")
    func isolatedServerDoesNotTouchGlobalState() async throws {
        let globalState = BrowserAPIHarness.makeAppState()
        __myCoderAppState = globalState
        defer { __myCoderAppState = nil }
        let sessionsBefore = globalState.sessions.map(\.id)

        // Сервер с собственным источником состояния не должен ни увидеть
        // глобальный AppState, ни создать в нём сессию: параллельная suite
        // (HTTP-маршруты) ставит свой state в глобал, и POST /api/send
        // мутировал бы чужое состояние (флап `actions: select`, 2026-12-02).
        let isolated = MyCoderAPIServer()
        isolated.appStateProvider = { nil }

        let payload = json(await isolated.handleSend(body: #"{"message":"hi"}"#))
        #expect(payload["error"] as? String == "app not ready")
        #expect(globalState.sessions.map(\.id) == sessionsBefore)
        #expect(globalState.selectedSession == nil)
    }

    @Test("actions: resolveSendTargets — chatId материализует сессию из БД")
    func resolveByChatID() throws {
        let state = actionsState()
        let session = state.createStandaloneSession(title: "Resolve chat")
        // Новое состояние БЕЗ сессии в памяти — путь материализации из БД.
        __myCoderAppState = state
        let target = MyCoderAPIServer.resolveSendTargets(
            appState: state, providerId: nil, modelId: nil,
            chatId: session.id, message: "hi")
        #expect(target.chatID == session.id)
        #expect(state.selectedSession?.id == session.id, "сессия выбрана после материализации")
    }

    @Test("actions: resolveSendTargets — workspace → project-сессия")
    func resolveCreatesProjectSession() throws {
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let state = actionsState()
        state.selectedWorkspace = Workspace(name: "Actions ws", path: project.path)
        __myCoderAppState = state

        let target = MyCoderAPIServer.resolveSendTargets(
            appState: state, providerId: nil, modelId: nil,
            chatId: nil, message: "работай")
        #expect(!target.chatID.isEmpty)
        // Проектная сессия指向 на каталог workspace'а.
        #expect(state.selectedSession?.directory == project.path)
    }

    @Test("actions: resolveSendTargets — без workspace → standalone")
    func resolveCreatesStandalone() throws {
        let state = actionsState()
        __myCoderAppState = state
        let target = MyCoderAPIServer.resolveSendTargets(
            appState: state, providerId: nil, modelId: nil,
            chatId: nil, message: "solitary")
        #expect(!target.chatID.isEmpty)
        // Заголовок из сообщения, когда оно непустое.
        #expect(state.selectedSession?.title == "solitary")
    }

    @Test("actions: resolveSendTargets — echo несёт ПРИМЕНЁННОЕ состояние")
    func resolveAppliesSelection() throws {
        let state = actionsState()
        __myCoderAppState = state
        let target = MyCoderAPIServer.resolveSendTargets(
            appState: state, providerId: "p-unknown", modelId: "m-unknown",
            chatId: nil, message: "")
        // Провайдер применён как запрошен (selectProvider без валидации каталога),
        // а модель — нет: "m-unknown" не проходит каскад провайдера, и echo
        // честно отдаёт "" вместо несуществующей модели (контракт /api/send:
        // ответ = фактическое состояние, 2026-11-19).
        #expect(target.providerID == "p-unknown")
        #expect(target.modelID == "")
        // Пустое сообщение → заголовок по умолчанию.
        #expect(state.selectedSession?.title == "API Chat")
    }

    // MARK: - handleSend

    @Test("actions: send — guard'ы (нет сообщения / нет state)")
    func sendGuards() async throws {
        __myCoderAppState = actionsState()
        #expect(errorText(await actionsServer.handleSend(body: "{}")) == "message is required")
        #expect(errorText(await actionsServer.handleSend(body: "not-json")) == "message is required")
        #expect(errorText(await actionsServer.handleSend(body: #"{"message":42}"#)) == "message is required")
        #expect(errorText(await BrowserAPIHarness.withoutAppState {
            await actionsServer.handleSend(body: #"{"message":"hi"}"#)
        }) == "app not ready")
    }

    @Test("actions: send — happy path: sent + chatId + echo provider/model")
    func sendHappyPath() async throws {
        let state = actionsState()
        __myCoderAppState = state
        let payload = json(await actionsServer.handleSend(
            body: #"{"message":"отправь это","chatId":""}"#))
        #expect(payload["error"] == nil)
        #expect(payload["status"] as? String == "sent")
        #expect(payload["message"] as? String == "отправь это")
        // Чат создан сессией-целью (standalone, нет workspace).
        #expect(!(payload["chatId"] as? String ?? "").isEmpty)
        #expect(payload["chatId"] as? String == state.selectedSession?.id)
        #expect(payload["providerId"] is String)
        #expect(payload["modelId"] is String)
    }

    // MARK: - jsonResponse / notFound

    @Test("actions: jsonResponse/notFound — формаHTTP-ответа")
    func responseHelpers() {
        let ok = json(actionsServer.jsonResponse(["ok": true]))
        #expect(ok["ok"] as? Bool == true)
        let nf = actionsServer.notFound()
        #expect(nf.hasPrefix("HTTP/1.1 404"))
    }
}