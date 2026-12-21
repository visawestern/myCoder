import AppKit
import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие веток `perform`, не затронутых базовым пакетом: создание,
/// переименование, удаление и экспорт сессий, отправка/остановка сообщения,
/// откат диалога, активация приложения и списки скриншотов/дерева.
///
/// Входы: изолированный тестовый дом UserDefaults (AppState пишет в
/// изолированную тестовую БД), временной каталог для экспорта.
/// Выходы: проверенные ответы роутера, применённые к AppState мутации и
/// зафиксированные уведомления NotificationCenter.
@MainActor
@Suite("AppActionRouter — сессии, чат, UI-действия", .serialized)
struct AppActionRouterSessionActionsTests {

    private func makeState() -> AppState {
        AppState(
            defaults: TestDefaults("action-session"),
            databaseBridge: DatabaseBridge(db: .createInMemory())
        )
    }

    private func expectAppError(
        _ text: String,
        perform: () async throws -> [String: Any]
    ) async {
        do {
            _ = try await perform()
            Issue.record("unexpected success")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains(text))
        } catch {
            Issue.record("wrong error type")
        }
    }

    // MARK: - session lifecycle

    @Test("session.new/rename/select/delete: полный цикл")
    func sessionLifecycle() async throws {
        let state = makeState()

        let created = try await AppActionRouter.shared.perform(
            action: "session.new", params: ["title": "Api chat"], appState: state)
        let sessionID = created["id"] as? String ?? ""
        #expect(created["title"] as? String == "Api chat")
        #expect(created["directory"] is String)
        #expect(created["updatedAt"] is TimeInterval)
        #expect(state.sessions.contains { $0.id == sessionID })
        #expect(state.selectedSession?.id == sessionID)

        // Заголовок по умолчанию, когда параметр не передан.
        let defaulted = try await AppActionRouter.shared.perform(
            action: "session.new", params: [:], appState: state)
        #expect(defaulted["title"] as? String == "New chat")

        let renamed = try await AppActionRouter.shared.perform(
            action: "session.rename", params: ["id": sessionID, "title": "Renamed"], appState: state)
        #expect(renamed["id"] as? String == sessionID)
        #expect(renamed["title"] as? String == "Renamed")

        let listed = try await AppActionRouter.shared.perform(
            action: "session.list", params: [:], appState: state)
        #expect((listed["sessions"] as? [[String: Any]])?.count == 2)

        let selected = try await AppActionRouter.shared.perform(
            action: "session.select", params: ["id": sessionID], appState: state)
        #expect(selected["selectedSessionId"] as? String == sessionID)

        let deleted = try await AppActionRouter.shared.perform(
            action: "session.delete", params: ["id": sessionID], appState: state)
        #expect(deleted["deleted"] as? String == sessionID)
        #expect(!state.sessions.contains { $0.id == sessionID })
    }

    @Test("session.list: независимые AppState не делят standalone-чаты")
    func standaloneSessionListsAreIndependentAcrossStates() async throws {
        let first = makeState()
        let second = makeState()
        _ = first.createStandaloneSession(title: "Foreign chat")

        let created = try await AppActionRouter.shared.perform(
            action: "session.new", params: ["title": "Owned chat"], appState: second)
        let ownedID = created["id"] as? String ?? ""
        let listed = try await AppActionRouter.shared.perform(
            action: "session.list", params: [:], appState: second)
        let rows = listed["sessions"] as? [[String: Any]] ?? []

        #expect(rows.count == 1)
        #expect(rows.first?["id"] as? String == ownedID)
        #expect(first.sessions.count == 1)
        #expect(first.sessions.first?.title == "Foreign chat")
    }

    @Test("session.new/rename: отсутствующие параметры")
    func sessionParamErrors() async throws {
        let state = makeState()
        await expectAppError("Missing parameter: id") {
            try await AppActionRouter.shared.perform(
                action: "session.rename", params: ["title": "x"], appState: state)
        }
        await expectAppError("Missing parameter: title") {
            try await AppActionRouter.shared.perform(
                action: "session.rename", params: ["id": "x"], appState: state)
        }
        await expectAppError("Missing parameter: id") {
            try await AppActionRouter.shared.perform(
                action: "session.delete", params: [:], appState: state)
        }
        await expectAppError("Missing parameter: id") {
            try await AppActionRouter.shared.perform(
                action: "session.export", params: [:], appState: state)
        }
    }

    @Test("session.export: запись в указанный путь и отказ на неизвестной сессии")
    func sessionExport() async throws {
        let state = makeState()
        let created = try await AppActionRouter.shared.perform(
            action: "session.new", params: ["title": "Export me"], appState: state)
        let sessionID = created["id"] as? String ?? ""

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-export-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: destination) }

        let exported = try await AppActionRouter.shared.perform(
            action: "session.export",
            params: ["id": sessionID, "path": destination.path],
            appState: state)
        #expect(exported["path"] as? String == destination.path)
        #expect(exported["bytes"] is Int)
        #expect(FileManager.default.fileExists(atPath: destination.path))

        await expectAppError("Not found: session transcript") {
            try await AppActionRouter.shared.perform(
                action: "session.export",
                params: ["id": "no-such-session", "path": destination.path],
                appState: state)
        }
    }

    // MARK: - chat

    @Test("chat.send/chat.stop: уведомления доходят до подписчиков")
    func chatSendAndStop() async throws {
        final class Box: @unchecked Sendable {
            var sentMessage: String?
            var sentChatID: String?
            var stopped = false
            var stoppedNeighbor = false
            var broadcast = false
        }
        let box = Box()
        let state = makeState()
        let neighbor = makeState()
        let owner = state.environment
        let otherOwner = neighbor.environment
        let sendToken = NotificationCenter.default.addObserver(
            forName: .apiSendRequested, object: nil, queue: nil) { notification in
                box.sentMessage = notification.userInfo?["message"] as? String
                box.sentChatID = notification.userInfo?["chatId"] as? String
            }
        let stopToken = NotificationCenter.default.addObserver(
            forName: WindowGenerationStopNotification.name, object: nil, queue: nil) { notice in
                box.stopped = WindowGenerationStopNotification.reaches(notice, owner: owner)
                box.stoppedNeighbor = WindowGenerationStopNotification.reaches(notice, owner: otherOwner)
            }
        let broadcastToken = NotificationCenter.default.addObserver(
            forName: .stopGeneration, object: nil, queue: nil) { _ in
                box.broadcast = true
            }
        defer {
            NotificationCenter.default.removeObserver(sendToken)
            NotificationCenter.default.removeObserver(stopToken)
            NotificationCenter.default.removeObserver(broadcastToken)
        }

        let created = try await AppActionRouter.shared.perform(
            action: "session.new", params: ["title": "Target chat"], appState: state)
        let chatID = created["id"] as? String ?? ""

        let sent = try await AppActionRouter.shared.perform(
            action: "chat.send",
            params: ["message": "hello", "chatId": chatID],
            appState: state)
        #expect(sent["status"] as? String == "sent")
        #expect(sent["chatId"] as? String == chatID)
        #expect(box.sentMessage == "hello")
        #expect(box.sentChatID == chatID)

        let otherChat = try await AppActionRouter.shared.perform(
            action: "chat.stop", params: ["chatId": "not-the-selected-chat"], appState: state)
        #expect(otherChat["status"] as? String == "idle")
        #expect(!box.stopped)

        let stopped = try await AppActionRouter.shared.perform(
            action: "chat.stop", params: [:], appState: state)
        #expect(stopped["status"] as? String == "stopping")
        #expect(box.stopped)
        #expect(!box.stoppedNeighbor)
        #expect(!box.broadcast)
    }

    @Test("chat.send: отсутствующее сообщение")
    func chatSendMissingMessage() async throws {
        let state = makeState()
        await expectAppError("Missing parameter: message") {
            try await AppActionRouter.shared.perform(
                action: "chat.send", params: [:], appState: state)
        }
    }

    // MARK: - rollback / activate / ui

    @Test("chat.rollback: сообщение и чат из параметров")
    func chatRollback() async throws {
        final class Box: @unchecked Sendable {
            var messageID: String?
            var chatID: String?
        }
        let box = Box()
        let token = NotificationCenter.default.addObserver(
            forName: .rollbackRequested, object: nil, queue: nil) { notification in
                box.messageID = notification.userInfo?["messageId"] as? String
                box.chatID = notification.userInfo?["chatId"] as? String
            }
        defer { NotificationCenter.default.removeObserver(token) }

        let state = makeState()
        let result = try await AppActionRouter.shared.perform(
            action: "chat.rollback",
            params: ["messageId": "m1", "chatId": "c1"],
            appState: state)
        #expect(result["ok"] as? Bool == true)
        #expect(result["messageId"] as? String == "m1")
        #expect(result["chatId"] as? String == "c1")
        #expect(box.messageID == "m1")
        #expect(box.chatID == "c1")

        // chatId по умолчанию — выбранная сессия.
        _ = try await AppActionRouter.shared.perform(
            action: "session.new", params: ["title": "Rollback chat"], appState: state)
        let selectedID = state.selectedSession?.id ?? ""
        let fallback = try await AppActionRouter.shared.perform(
            action: "chat.rollback", params: ["messageId": "m2"], appState: state)
        #expect(fallback["chatId"] as? String == selectedID)
        #expect(box.chatID == selectedID)
    }

    @Test("app.activate и ui.screenshots.list/ui.click: ошибки без окна")
    func activateAndLists() async throws {
        let state = makeState()
        // Мост accessibility требует инициализированного NSApplication.
        _ = NSApplication.shared
        // AX-швы — глобальные статики: без лока их подменяют параллельные
        // тесты моста, а без подмены ответ зависит от того, выдал ли macOS
        // раннеру Accessibility (тогда приходит отказ в разрешении, а не
        // «No key window»).
        let restoreBridge = AppAccessibilityBridgeTestLock.pinTrustedWithoutWindow()
        defer { restoreBridge() }

        let activated = try await AppActionRouter.shared.perform(
            action: "app.activate", params: [:], appState: state)
        #expect(activated["status"] as? String == "activated")

        let shots = try await AppActionRouter.shared.perform(
            action: "ui.screenshots.list", params: [:], appState: state)
        #expect(shots["screenshots"] is [[String: Any]])

        // Ключевого окна нет — клик и ввод отклоняются честной ошибкой.
        await expectAppError("No key window") {
            try await AppActionRouter.shared.perform(
                action: "ui.click", params: ["title": "Anything"], appState: state)
        }
        await expectAppError("No key window") {
            try await AppActionRouter.shared.perform(
                action: "ui.setValue", params: ["value": "x"], appState: state)
        }
    }

    @Test("Неизвестное действие и отсутствующие параметры навигации")
    func unknownAndMissingActions() async throws {
        let state = makeState()
        await expectAppError("Unknown action") {
            try await AppActionRouter.shared.perform(
                action: "no.such.action", params: [:], appState: state)
        }
        await expectAppError("Missing parameter: providerID") {
            try await AppActionRouter.shared.perform(
                action: "context.compaction.chooseModel", params: [:], appState: state)
        }
        await expectAppError("Missing parameter: message") {
            try await AppActionRouter.shared.perform(
                action: "git.commit", params: [:], appState: state)
        }
    }
}