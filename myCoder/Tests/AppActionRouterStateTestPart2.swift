import AppKit
import Foundation
import Testing
@testable import myCoder

extension AppActionRouterStateTests {
    @Test("Безопасные действия app.flag.set: три имени и неизвестное")
    func appFlagSet() async throws {
        let state = makeState()
        for (name, keyPath) in [("maxTokens", \AppState.maxTokens),
                                ("askBeforeChanges", \AppState.askBeforeChanges),
                                ("inputDropdownEnabled", \AppState.inputDropdownEnabled)] {
            let result = try await AppActionRouter.shared.perform(
                action: "app.flag.set", params: ["name": name, "value": true], appState: state)
            #expect(result["name"] as? String == name)
            #expect(result["value"] as? Bool == true)
            #expect(state[keyPath: keyPath])

            let off = try await AppActionRouter.shared.perform(
                action: "app.flag.set", params: ["name": name, "value": false], appState: state)
            #expect(off["value"] as? Bool == false)
            #expect(!state[keyPath: keyPath])
        }

        do {
            _ = try await AppActionRouter.shared.perform(
                action: "app.flag.set", params: ["name": "nope", "value": true], appState: state)
            Issue.record("unexpected success for app.flag.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter name: nope"))
        } catch {
            Issue.record("wrong error type for app.flag.set")
        }
    }

    // MARK: - perform: списки

    @Test("Безопасные действия списков: project/session/provider/model/goal")
    func listingActions() async throws {
        let state = richState()

        let projects = try await AppActionRouter.shared.perform(
            action: "project.list", params: [:], appState: state)
        let projectRows = projects["workspaces"] as? [[String: Any]]
        #expect(projectRows?.count == 1)

        let projectsState = try await AppActionRouter.shared.perform(
            action: "project.state", params: [:], appState: state)
        #expect(projectsState["workspace"] is NSNull)

        let sessions = try await AppActionRouter.shared.perform(
            action: "session.list", params: [:], appState: state)
        let sessionRows = sessions["sessions"] as? [[String: Any]]
        #expect(sessionRows?.count == 1)
        #expect(sessions["selectedSessionId"] as? String == "s1")

        let archivedWeb = try #require(state.defaults.data(forKey: WebProviderStore.storageKey))
        let archive = try JSONDecoder().decode([WebProviderConfig].self, from: archivedWeb)
        #expect(archive.map(\.id) == ["web1", "web2"])
        let providers = try await AppActionRouter.shared.perform(
            action: "provider.list", params: [:], appState: state)
        let providerRows = try #require(providers["providers"] as? [[String: Any]])
        #expect(providerRows.map { $0["id"] as? String } == ["srv", "empty", "custom"])
        let server = providerRows.first { $0["id"] as? String == "srv" }
        #expect(server?["models"] as? [String] == ["a-model", "b-model"])
        #expect(server?["isConnected"] as? Bool == true)
        let empty = providerRows.first { $0["id"] as? String == "empty" }
        #expect(empty?["models"] as? [String] == [])
        #expect(empty?["isConnected"] as? Bool == false)
        let direct = providerRows.first { $0["id"] as? String == "custom" }
        #expect(direct?["models"] as? [String] == ["m1", "m0"])
        #expect(direct?["isConnected"] as? Bool == true)
        #expect(state.defaults.data(forKey: WebProviderStore.storageKey) == archivedWeb)

        let models = try await AppActionRouter.shared.perform(
            action: "model.list", params: [:], appState: state)
        #expect(models["models"] as? [String] != nil)
        #expect(models["selectedModel"] is String)

        let selectedProvider = try await AppActionRouter.shared.perform(
            action: "provider.select", params: ["id": "custom"], appState: state)
        #expect(selectedProvider["providerId"] as? String == "custom")
        #expect(state.selectedProviderID == "custom")

        let selectedModel = try await AppActionRouter.shared.perform(
            action: "model.select", params: ["id": "m0"], appState: state)
        #expect(selectedModel["modelId"] as? String == "m0")
        #expect(state.selectedModel == "m0")

        let goalState = try await AppActionRouter.shared.perform(
            action: "goal.state", params: [:], appState: state)
        #expect(goalState["goals"] is [[String: Any]])
        #expect(goalState["activeGoalId"] != nil)

        let goalList = try await AppActionRouter.shared.perform(
            action: "goal.list", params: [:], appState: state)
        #expect(goalList["goals"] is [[String: Any]])

        // Мост accessibility требует инициализированного NSApplication:
        // `activate()` разыменовывает NSApp (fatal error при nil).
        _ = NSApplication.shared
        // Ответ ui.tree зависит от AX-разрешения раннера и от подмен
        // параллельных тестов моста — фиксируем «доверенный, без окна».
        let restoreBridge = AppAccessibilityBridgeTestLock.pinTrustedWithoutWindow()
        defer { restoreBridge() }
        let uiTree = try await AppActionRouter.shared.perform(
            action: "ui.tree", params: [:], appState: state)
        #expect(uiTree["trusted"] as? Bool == true)
        #expect(uiTree["nodes"] is [[String: Any]])
    }

    @Test("Безопасные действия wizard.*: сохранение, спека, узлы, финиш")
    func wizardActions() async throws {
        let state = makeState()
        let project = try makeTempProject("wizard-actions")
        defer { cleanup(projectPath: project.path, directory: project) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        let saved = try await AppActionRouter.shared.perform(
            action: "wizard.save",
            params: ["goal": "Offline notes", "stack": "SwiftUI",
                     "constraints": "No network", "plannerModel": "free", "coderModel": "free"],
            appState: state)
        let draft = saved["draft"] as? [String: Any]
        #expect(draft?["goal"] as? String == "Offline notes")
        #expect(draft?["step"] as? String == SpecWizardStep.interview.rawValue)

        let spec = try await AppActionRouter.shared.perform(
            action: "wizard.spec.edit",
            params: ["markdown": "# Spec\n\nOffline notes."],
            appState: state)
        #expect(spec["specification"] as? String == "# Spec\n\nOffline notes.")
        let specDraft = spec["draft"] as? [String: Any]
        #expect(specDraft?["specVersion"] as? Int == 1)

        let next = try await AppActionRouter.shared.perform(
            action: "wizard.node.next", params: [:], appState: state)
        #expect(next["node"] is NSNull)
        #expect(next["reason"] as? String == "No runnable node")

        let finished = try await AppActionRouter.shared.perform(
            action: "wizard.finish", params: ["forced": true], appState: state)
        #expect(finished["projectPath"] as? String == ChatSession.normalizedPath(project.path))
        #expect(state.activeSpecWizardProjectPath == nil)
    }

    // MARK: - perform: ошибки параметров

    @Test("Ошибочные параметры: невалидные значения и отсутствующие")
    func invalidParameters() async throws {
        let state = makeState()

        do {
            _ = try await AppActionRouter.shared.perform(
                action: "app.language.set", params: ["language": "klingon"], appState: state)
            Issue.record("unexpected success for app.language.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter language: klingon"))
        } catch {
            Issue.record("wrong error type for app.language.set")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "app.language.set", params: [:], appState: state)
            Issue.record("unexpected success for app.language.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: language"))
        } catch {
            Issue.record("wrong error type for app.language.set")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "app.agentMode.set", params: ["mode": "Fly"], appState: state)
            Issue.record("unexpected success for app.agentMode.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter mode: Fly"))
        } catch {
            Issue.record("wrong error type for app.agentMode.set")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "app.accessLevel.set", params: ["level": "Root"], appState: state)
            Issue.record("unexpected success for app.accessLevel.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter level: Root"))
        } catch {
            Issue.record("wrong error type for app.accessLevel.set")
        }

        do {
            _ = try await AppActionRouter.shared.perform(
                action: "session.select", params: ["id": "missing"], appState: state)
            Issue.record("unexpected success for session.select")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: session missing"))
        } catch {
            Issue.record("wrong error type for session.select")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "session.export", params: ["id": "missing"], appState: state)
            Issue.record("unexpected success for session.export")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: session transcript missing"))
        } catch {
            Issue.record("wrong error type for session.export")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.state", params: [:], appState: state)
            Issue.record("unexpected success for wizard.state")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: path"))
        } catch {
            Issue.record("wrong error type for wizard.state")
        }
        // wizard-действия проверяют параметры только после резолва сессии,
        // поэтому сюда нужен существующий проект.
        let project = try makeTempProject("wizard-params")
        defer { cleanup(projectPath: project.path, directory: project) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.answer", params: [:], appState: state)
            Issue.record("unexpected success for wizard.answer")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: answer"))
        } catch {
            Issue.record("wrong error type for wizard.answer")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.spec.edit", params: [:], appState: state)
            Issue.record("unexpected success for wizard.spec.edit")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: markdown"))
        } catch {
            Issue.record("wrong error type for wizard.spec.edit")
        }
        // Узел резолвится до чтения `status`, поэтому пустые параметры дают notFound.
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.node.status", params: [:], appState: state)
            Issue.record("unexpected success for wizard.node.status")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.status")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.node.status", params: ["nodeId": "n1", "status": "wrong"], appState: state)
            Issue.record("unexpected success for wizard.node.status")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.status")
        }
        // Мост accessibility требует инициализированного NSApplication.
        _ = NSApplication.shared
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "ui.setValue", params: [:], appState: state)
            Issue.record("unexpected success for ui.setValue")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: value"))
        } catch {
            Issue.record("wrong error type for ui.setValue")
        }
    }

    @Test("Ошибочные параметры wizard.*: путь/узлы не найдены")
    func wizardNotFoundErrors() async throws {
        let state = makeState()

        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.state", params: ["path": "/nope"], appState: state)
            Issue.record("unexpected success for wizard.state")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: folder /nope"))
        } catch {
            Issue.record("wrong error type for wizard.state")
        }

        let project = try makeTempProject("wizard-missing-node")
        defer { cleanup(projectPath: project.path, directory: project) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.node.status",
                params: ["nodeId": "n1", "status": "done"],
                appState: state)
            Issue.record("unexpected success for wizard.node.status")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.status")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.node.start", params: ["nodeId": "n1"], appState: state)
            Issue.record("unexpected success for wizard.node.start")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.start")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.node.linkSession",
                params: ["nodeId": "n1", "sessionId": "s1"],
                appState: state)
            Issue.record("unexpected success for wizard.node.linkSession")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.linkSession")
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "wizard.interview.start", params: [:], appState: state)
            Issue.record("unexpected success for wizard.interview.start")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Save the project brief and model roles first"))
        } catch {
            Issue.record("wrong error type for wizard.interview.start")
        }
    }
}
