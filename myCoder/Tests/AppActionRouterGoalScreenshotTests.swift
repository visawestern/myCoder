import AppKit
import Foundation
import Testing
@testable import myCoder

/// Покрытие оставшихся веток роутера, которые выполняются без сети и без
/// записи в настоящий home: скриншот без видимого окна и управление
/// компакцией контекста.
///
/// Входы: изолированный тестовый дом UserDefaults; реальный home доступен
/// только на чтение.
/// Выходы: проверенные ответы роутера и зафиксированные ошибки.
/// Примечание: `goal.*` здесь специально не покрываются через `perform` —
/// `AppActionRouter.homeDirectory` указывает на настоящий home, поэтому
/// результат зависел бы от целей пользователя в `~/.mycoder/goals.json`.
@MainActor
@Suite("AppActionRouter — скриншот и управление компакцией", .serialized)
struct AppActionRouterGoalScreenshotTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "action-shot-\(UUID().uuidString)")!)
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

    @Test("ui.screenshot с путём: окна нет — захват отклонён")
    func screenshotWithoutWindow() async throws {
        let state = makeState()
        // Захват разыменовывает NSApp — инициализируем приложение.
        _ = NSApplication.shared
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: destination) }

        await expectAppError("capture failed") {
            try await AppActionRouter.shared.perform(
                action: "ui.screenshot", params: ["path": destination.path], appState: state)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("goal.state/goal.list: чтение настоящего хранилища без записей")
    func goalReadsWithoutWrites() async throws {
        let state = makeState()
        let goalState = try await AppActionRouter.shared.perform(
            action: "goal.state", params: [:], appState: state)
        #expect(goalState["goals"] is [[String: Any]])
        #expect(goalState["activeGoalId"] != nil)

        let goalList = try await AppActionRouter.shared.perform(
            action: "goal.list", params: ["chatID": "chat-1"], appState: state)
        #expect(goalList["goals"] is [[String: Any]])
    }

    @Test("goal.state/goal.list: параметры chatID/projectPath сужают контекст")
    func goalContextParameters() async throws {
        let state = makeState()
        let scoped = try await AppActionRouter.shared.perform(
            action: "goal.state",
            params: ["chatID": "chat-1", "projectPath": "/tmp/whatever"],
            appState: state)
        #expect(scoped["goals"] is [[String: Any]])
    }

    @Test("context.compaction.chooseModel: уведомление с выбором модели")
    func compactionChooseModel() async throws {
        final class Box: @unchecked Sendable {
            var action: String?
            var providerID: String?
            var modelID: String?
        }
        let box = Box()
        let token = NotificationCenter.default.addObserver(
            forName: .apiCompactionControlRequested, object: nil, queue: nil) { notification in
                box.action = notification.userInfo?["action"] as? String
                box.providerID = notification.userInfo?["providerID"] as? String
                box.modelID = notification.userInfo?["modelID"] as? String
            }
        defer { NotificationCenter.default.removeObserver(token) }

        let state = makeState()
        _ = try await AppActionRouter.shared.perform(
            action: "context.compaction.chooseModel",
            params: ["providerID": "p1", "modelID": "m1"],
            appState: state)
        #expect(box.action == "chooseModel")
        #expect(box.providerID == "p1")
        #expect(box.modelID == "m1")
    }
}