import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// `browser_fetch` and the sub-agent tool were dead on every direct
/// (local / OpenAI-compatible) model: the executor was built without a bridge,
/// so the tool answered "requires an active browser session (bridge not
/// available)" even with the engine running on 5390. Live run 2026-11-04:
/// mercury-3 called browser_fetch, got that error, and fell back to web_fetch.
@Suite("Мост браузера в исполнителе инструментов")
@MainActor
struct ExecutorBridgeWiringTests {

    @Test("Исполнитель direct-пути получает мост браузера")
    func directExecutorHasBridge() {
        let executor = ProjectWebToolExecutor.bridged(
            projectRoot: "/tmp/proj",
            accessLevel: .askBeforeChanges,
            services: ToolRuntimeServices()
        )
        #expect(executor.bridge != nil,
                "browser_fetch не сможет работать: мост не подключён")
    }

    @Test("Мост указывает на тот же профиль, что и движок")
    func bridgeUsesEngineProfile() {
        let executor = ProjectWebToolExecutor.bridged(
            projectRoot: "/tmp/proj",
            accessLevel: .askBeforeChanges,
            services: ToolRuntimeServices()
        )
        #expect(executor.bridge is AntiBrowserAutomationBridge)
    }


    @Test("Without a captured tab, no fallback bridge is created")
    func missingBrowserKeyDoesNotAcquireBridge() {
        let registry = AntiBrowserTabManager.shared
        let keysBefore = registry.allBridges().map { Data($0.key.utf8) }
        let executor = ProjectWebToolExecutor.bridged(projectRoot: "", tabKey: nil, services: ToolRuntimeServices())
        #expect(executor.bridge == nil)
        #expect(registry.allBridges().map { Data($0.key.utf8) } == keysBefore)
    }

    @Test("An exact route cannot reuse a normalization-equivalent bridge key")
    func bridgeRejectsUnicodeAlias() {
        let prefix = UUID().uuidString
        let composed = prefix + "é"
        let decomposed = prefix + "é"
        let registry = AntiBrowserTabManager.shared
        let first = registry.bridge(tabKey: composed)
        defer { registry.release(key: composed) }
        let executor = ProjectWebToolExecutor.bridged(projectRoot: "", tabKey: decomposed, services: ToolRuntimeServices())
        #expect(executor.bridge == nil)
        let exact = ProjectWebToolExecutor.bridged(projectRoot: "", tabKey: composed, services: ToolRuntimeServices())
        #expect(exact.bridge as? AntiBrowserAutomationBridge === first)
    }

    @Test("Only a project-owned executor initializes its undo namespace")
    func standaloneBridgeDoesNotInitializeUndoNamespace() {
        let fallback = "/synthetic/standalone-fallback"
        let project = "/synthetic/registered-project"
        var openedPaths: [String] = []
        let recordUndoOpen: (String) throws -> ProjectUndoManager = { path in
            openedPaths.append(path)
            throw ProjectUndoError.entryNotFound
        }

        let standalone = ProjectWebToolExecutor.bridged(
            projectRoot: fallback, isProjectless: true, tabKey: nil,
            services: ToolRuntimeServices(), makeUndoManager: recordUndoOpen)
        #expect(standalone.projectRoot == fallback)
        #expect(standalone.undoManager == nil)
        #expect(openedPaths.isEmpty)

        _ = ProjectWebToolExecutor.bridged(
            projectRoot: project, tabKey: nil,
            services: ToolRuntimeServices(), makeUndoManager: recordUndoOpen)
        #expect(openedPaths == [project])
    }

    @Test("Корень проекта и уровень доступа не теряются")
    func wiringKeepsExecutorSettings() {
        let executor = ProjectWebToolExecutor.bridged(
            projectRoot: "/tmp/proj",
            accessLevel: .fullAccess,
            services: ToolRuntimeServices()
        )
        #expect(executor.projectRoot == "/tmp/proj")
        #expect(executor.accessLevel == .fullAccess)
    }
}
