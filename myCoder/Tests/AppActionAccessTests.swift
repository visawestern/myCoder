import Testing
import Foundation
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Phase 4.1: уровни доступа действий. Remote-канал (запечатанные вызовы
/// пульта) раньше диспатчил ЛЮБОЕ действие роутера; теперь DENY BY DEFAULT:
/// чтения — remoteAllowed, необратимое/одобрения — confirmationRequired
/// (флаг confirm), всё остальное — localOnly.
@Suite("App action access — remote deny by default")
struct AppActionAccessTests {

    private var levels: [String: ActionAccessLevel] {
        AppActionAccessPolicy.levelsByAction(catalog: AppActionRouter.catalog)
    }

    @Test("каталог: у всех действий есть access, наборы не пересекаются и существуют")
    func catalogCarriesAccessLevels() {
        let names = AppActionRouter.catalog.compactMap { $0["name"] as? String }
        #expect(names.count == 110)
        for entry in AppActionRouter.catalog {
            let access = entry["access"] as? String
            #expect(["remoteAllowed", "localOnly", "confirmationRequired"].contains(access ?? ""),
                    "действие \(entry["name"] ?? "?") без валидного access: \(access ?? "nil")")
        }
        #expect(AppActionAccessPolicy.remoteAllowedActions.isDisjoint(with: AppActionAccessPolicy.confirmationActions))
        for name in AppActionAccessPolicy.remoteAllowedActions {
            #expect(names.contains(name), "remoteAllowed без действия в каталоге: \(name)")
        }
        for name in AppActionAccessPolicy.confirmationActions {
            #expect(names.contains(name), "confirmation без действия в каталоге: \(name)")
        }
    }

    @Test("политика: локальный канал не ограничен, remote — только чтения")
    func policyLocalVsRemote() {
        #expect(AppActionAccessPolicy.decision(
            action: "terminal.run", source: .local, params: [:], levels: levels) == .allow)
        #expect(AppActionAccessPolicy.decision(
            action: "app.state", source: .remote, params: [:], levels: levels) == .allow)
        #expect(AppActionAccessPolicy.decision(
            action: "session.list", source: .remote, params: [:], levels: levels) == .allow)
        guard case .deny = AppActionAccessPolicy.decision(
            action: "terminal.run", source: .remote, params: ["command": "ls"], levels: levels) else {
            Issue.record("remote terminal.run должен отклоняться")
            return
        }
        guard case .deny = AppActionAccessPolicy.decision(
            action: "no.such.action", source: .remote, params: [:], levels: levels) else {
            Issue.record("remote неизвестное действие должно отклоняться (deny by default)")
            return
        }
    }

    @Test("wizard actions are local-only for remote (F-R6-3)")
    func wizardDeniedRemote() {
        for action in ["wizard.state", "wizard.node.status"] {
            guard case .deny = AppActionAccessPolicy.decision(
                action: action, source: .remote, params: [:], levels: levels) else {
                Issue.record("\(action) должен отклоняться удалённо")
                return
            }
        }
    }

    @Test("политика: confirmation требует явный флаг confirm")
    func policyConfirmationFlag() {
        guard case .deny = AppActionAccessPolicy.decision(
            action: "session.delete", source: .remote, params: ["id": "x"], levels: levels) else {
            Issue.record("remote session.delete без confirm должен отклоняться")
            return
        }
        #expect(AppActionAccessPolicy.decision(
            action: "session.delete", source: .remote,
            params: ["id": "x", "confirm": true], levels: levels) == .allow)
        #expect(AppActionAccessPolicy.decision(
            action: "session.delete", source: .remote,
            params: ["id": "x", "confirm": "true"], levels: levels) == .allow)
        #expect(AppActionAccessPolicy.decision(
            action: "session.delete", source: .local, params: ["id": "x"], levels: levels) == .allow)
    }

    @MainActor
    @Test("роутер: remote-вызов мутирующего действия отклоняется до исполнения")
    func routerDeniesRemoteMutation() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "action-access-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        // Чтение проходит.
        let snapshot = try await router.perform(
            action: "app.state", params: [:], appState: state, source: .remote)
        #expect(snapshot["ok"] == nil || snapshot["selection"] != nil || !snapshot.isEmpty)
        // Мутация отклоняется ошибкой доступа, а не исполняется.
        do {
            _ = try await router.perform(
                action: "terminal.run", params: ["command": "echo should-not-run"],
                appState: state, source: .remote)
            Issue.record("remote terminal.run должен бросать accessDenied")
        } catch let error as AppActionError {
            guard case .accessDenied = error else {
                Issue.record("ожидался accessDenied, получено: \(error)")
                return
            }
        }
    }

    @MainActor
    @Test("роутер: remote ui.screenshot с чужим путём отклоняется, файл не тронут (F-R6-1)")
    func routerDeniesRemoteScreenshotPath() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "action-access-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        let victim = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-victim-\(UUID().uuidString).txt")
        try Data("ORIGINAL".utf8).write(to: victim)
        defer { try? FileManager.default.removeItem(at: victim) }

        // ui.screenshot — remoteAllowed (inline-снимок нужен пульту), но запись
        // по пути вызывающего с удалённого канала запрещена: иначе пульт с
        // токеном перезаписывает произвольные файлы PNG-байтами.
        do {
            _ = try await router.perform(
                action: "ui.screenshot", params: ["path": victim.path],
                appState: state, source: .remote)
            Issue.record("remote ui.screenshot с path должен бросать accessDenied")
        } catch let error as AppActionError {
            guard case .accessDenied = error else {
                Issue.record("ожидался accessDenied, получено: \(error)")
                return
            }
        }
        #expect((try? String(contentsOf: victim, encoding: .utf8)) == "ORIGINAL")
    }

    @MainActor
    @Test("роутер: remote ui.invoke отклоняется целиком, вложенный диспатч недостижим (F-R6-2)")
    func routerDeniesRemoteInvoke() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "action-access-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        do {
            _ = try await router.perform(
                action: "ui.invoke",
                params: ["action": "terminal.run", "params": ["command": "echo should-not-run"]],
                appState: state, source: .remote)
            Issue.record("remote ui.invoke должен бросать accessDenied")
        } catch let error as AppActionError {
            guard case .accessDenied = error else {
                Issue.record("ожидался accessDenied, получено: \(error)")
                return
            }
        }
    }
}
