import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Dispatch-ветви `AppActionRouter.perform`, ещё не задетые helper-тестами:
/// project.finder / project.creation / toolApproval.resolve.
@MainActor
@Suite("AppActionRouter — dispatch edge-ветви")
struct AppActionRouterDispatchEdgeTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("ar-dispatch"))
    }

    @Test("project.finder.open: без path и workspace → missingParameter")
    func finderMissingPath() async throws {
        let state = makeState()
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "project.finder.open", params: [:], appState: state
            )
            Issue.record("expected missingParameter")
        } catch {
            #expect("\(error)".contains("path") || "\(error)".contains("missing"))
        }
    }

    @Test("project.finder.open: явный path → status opened, Finder открывает рекордер, не система")
    func finderWithPath() async throws {
        // Раньше этот тест звал настоящий NSWorkspace.open("/tmp") и открывал
        // окно Finder на машине владельца (owner report 2026-12-06). Теперь
        // рекордер стоит на инстансе AppState — без глобальных швов.
        let opened = SendableBox<[URL]>([])
        let state = makeState()
        state.folderOpener = { url in opened.mutate { $0.append(url) } }
        let result = try await AppActionRouter.shared.perform(
            action: "project.finder.open", params: ["path": "/tmp"], appState: state
        )
        #expect(result["status"] as? String == "opened")
        #expect(result["path"] as? String == "/tmp")
        #expect(opened.value.map(\.path) == ["/tmp"])
    }

    @Test("ui.mouseMove/ui.mouseClick: в каталоге; без координат — missingParameter; без окна — ok:false")
    func mouseActionsCatalogAndGuards() async throws {
        let names = AppActionRouter.catalog.compactMap { $0["name"] as? String }
        #expect(names.contains("ui.mouseMove"))
        #expect(names.contains("ui.mouseClick"))

        let state = makeState()
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "ui.mouseMove", params: [:], appState: state
            )
            Issue.record("expected missingParameter for x")
        } catch {
            #expect("\(error)".contains("x"))
        }
        try await AppWindowEffectScope.withoutLiveWindows {
            let moved = try await AppActionRouter.shared.perform(
                action: "ui.mouseMove", params: ["x": 120, "y": 240], appState: state
            )
            #expect(moved["ok"] as? Bool == false)
            #expect(moved["error"] as? String == "no window")
        }
    }

    @Test("ui.rightClick/ui.menu/ui.menuClick: каталог, гварды координат и remote-доступ (owner 2026-12-14)")
    func rightClickAndMenuActions() async throws {
        let names = AppActionRouter.catalog.compactMap { $0["name"] as? String }
        #expect(names.contains("ui.rightClick"))
        #expect(names.contains("ui.menu"))
        #expect(names.contains("ui.menuClick"))

        let levels = AppActionAccessPolicy.levelsByAction(catalog: AppActionRouter.catalog)
        for name in ["ui.rightClick", "ui.menu", "ui.menuClick"] {
            #expect(levels[name] == .remoteAllowed, "\(name) must work remotely")
        }

        let state = makeState()
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "ui.rightClick", params: [:], appState: state
            )
            Issue.record("expected missingParameter for x")
        } catch {
            #expect("\(error)".contains("x"))
        }
        try await AppWindowEffectScope.withoutLiveWindows {
            let clicked = try await AppActionRouter.shared.perform(
                action: "ui.rightClick", params: ["x": 120, "y": 240], appState: state
            )
            #expect(clicked["ok"] as? Bool == false)
            #expect(clicked["error"] as? String == "no window")
        }
    }

    @Test("project.creation.begin/cancel: флаг и режим")
    func projectCreation() async throws {
        let state = makeState()
        let begun = try await AppActionRouter.shared.perform(
            action: "project.creation.begin", params: ["mode": "wizard"], appState: state
        )
        #expect(begun["showProjectCreation"] as? Bool == true)
        #expect(begun["mode"] as? String == "wizard")

        let cancelled = try await AppActionRouter.shared.perform(
            action: "project.creation.cancel", params: [:], appState: state
        )
        #expect(cancelled["showProjectCreation"] as? Bool == false)
    }

    @Test("toolApproval.resolve: уведомление и ответ")
    func toolApprovalResolve() async throws {
        let state = makeState()
        let receivedApprovalID = SendableBox<String?>(nil)
        let receivedApproved = SendableBox<Bool?>(nil)
        let observer = NotificationCenter.default.addObserver(
            forName: .localToolApprovalResolved, object: nil, queue: nil
        ) { note in
            receivedApprovalID.set(note.userInfo?["approvalID"] as? String)
            receivedApproved.set(note.userInfo?["approved"] as? Bool)
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let result = try await AppActionRouter.shared.perform(
            action: "toolApproval.resolve",
            params: ["id": "ap-1", "approved": true],
            appState: state
        )
        #expect(result["status"] as? String == "resolved")
        #expect(result["approvalID"] as? String == "ap-1")
        #expect(result["approved"] as? Bool == true)
        #expect(receivedApprovalID.value == "ap-1")
        #expect(receivedApproved.value == true)
    }
}
