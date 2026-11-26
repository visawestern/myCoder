import Foundation
import Testing
@testable import myCoder

/// REST-поверхность CEO-режима и каталог действий.
@Suite("CEO REST actions")
struct AppActionRouterCEOTests {

    @Test func catalogContainsCEOActions() {
        let names = AppActionRouter.catalog.compactMap { $0["name"] as? String }
        for name in ["ceo.submitTask", "ceo.state", "ceo.acceptSpec", "ceo.feedback",
                     "ceo.pause", "ceo.resume", "ceo.stop", "ceo.approval.resolve"] {
            #expect(names.contains(name), "missing \(name)")
        }
    }

    @MainActor
    @Test func actionsDriveController() async throws {
        let controller = CEOModeController()
        controller.ports.generateSpec = { _ in
            "## MOD-01: A\n- REQ: r\n- AC: a\ntest: TEST_MOD-01"
        }
        controller.ports.openChat = { _ in "chat" }
        controller.ports.sendTask = { _, _ in "TEST_MOD-01: PASS\nPASS: a" }
        let original = CEORouterRuntime.controller
        CEORouterRuntime.controller = controller
        defer { CEORouterRuntime.controller = original }

        let state = AppState(defaults: UserDefaults(suiteName: "ceo-router-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        let submitted = try await router.perform(action: "ceo.submitTask",
            params: ["task": "do it", "projectPath": "/tmp/p"], appState: state)
        #expect(submitted["phase"] as? String == "awaitingApproval")

        let listed = try await router.perform(action: "ceo.state", params: [:], appState: state)
        #expect((listed["task"] as? String) == "do it")

        let accepted = try await router.perform(action: "ceo.acceptSpec", params: [:], appState: state)
        #expect(accepted["phase"] as? String == "done")

        let paused = try await router.perform(action: "ceo.pause", params: [:], appState: state)
        #expect(paused["phase"] as? String == "done")

        let stopped = try await router.perform(action: "ceo.stop", params: [:], appState: state)
        #expect(stopped["phase"] as? String == "idle")
    }

    @MainActor
    @Test func approvalResolveRequiresID() {
        let state = AppState(defaults: UserDefaults(suiteName: "ceo-approval-\(UUID().uuidString)")!)
        let result = AppActionRouter.shared.ceoResolveApproval(params: ["approved": true])
        #expect(result["ok"] as? Bool == false)
        _ = state
    }
}
