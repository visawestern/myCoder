import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// REST-поверхность CEO-режима и каталог действий.
/// Serialized: tests swap the global `CEORouterRuntime.controller`.
@Suite("CEO REST actions", .serialized)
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
        var ports = CEOModeController.Ports()
        ports.selectProject = { _ in false }
        ports.applyGoal = { _ in }
        ports.persist = { _ in }
        ports.restore = { nil }
        let controller = CEOModeController(ports: ports)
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

        // acceptSpec не ждёт весь цикл: сразу .running, клиент опрашивает ceo.state.
        let accepted = try await router.perform(action: "ceo.acceptSpec", params: [:], appState: state)
        #expect(accepted["phase"] as? String == "running")
        await ceoWaitUntil { controller.snapshot.phase == .done }
        let finished = try await router.perform(action: "ceo.state", params: [:], appState: state)
        #expect(finished["phase"] as? String == "done")

        let paused = try await router.perform(action: "ceo.pause", params: [:], appState: state)
        #expect(paused["phase"] as? String == "done")

        let stopped = try await router.perform(action: "ceo.stop", params: [:], appState: state)
        #expect(stopped["phase"] as? String == "idle")
    }

    /// R9: REST-вызовы возвращаются сразу, повторный accept/resume не
    /// запускает второй цикл, пока первый «в полёте».
    @MainActor
    @Test func acceptAndResumeReturnImmediatelyAndNeverStartSecondDrain() async throws {
        var ports = CEOModeController.Ports()
        ports.selectProject = { _ in false }
        ports.applyGoal = { _ in }
        ports.persist = { _ in }
        ports.restore = { nil }
        ports.generateSpec = { _ in "## MOD-01: A\n- REQ: r\n- AC: a\ntest: TEST_MOD-01" }
        ports.openChat = { _ in "chat" }
        let gate = CEOTestGate()
        var sends = 0
        ports.sendTask = { _, _ in
            sends += 1
            await gate.wait()
            return "TEST_MOD-01: PASS\nPASS: a"
        }
        let controller = CEOModeController(ports: ports)
        let original = CEORouterRuntime.controller
        CEORouterRuntime.controller = controller
        defer { CEORouterRuntime.controller = original }

        let state = AppState(defaults: UserDefaults(suiteName: "ceo-router-bg-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        _ = try await router.perform(action: "ceo.submitTask",
            params: ["task": "do it", "projectPath": "/tmp/p"], appState: state)
        let accepted = try await router.perform(action: "ceo.acceptSpec", params: [:], appState: state)
        #expect(accepted["phase"] as? String == "running")
        await ceoWaitUntil { sends == 1 }

        let again = try await router.perform(action: "ceo.acceptSpec", params: [:], appState: state)
        #expect(again["phase"] as? String == "running")
        _ = try await router.perform(action: "ceo.pause", params: [:], appState: state)
        let resumed = try await router.perform(action: "ceo.resume", params: [:], appState: state)
        #expect(resumed["phase"] as? String == "paused")
        #expect(sends == 1)

        gate.open()
        await ceoWaitUntil { !controller.isRunning }
        #expect(sends == 1)
        #expect(controller.snapshot.statuses["MOD-01"] == .accepted)

        // Теперь цикла нет — resume стартует новый и доводит до done.
        let restarted = try await router.perform(action: "ceo.resume", params: [:], appState: state)
        #expect(restarted["phase"] as? String == "running")
        await ceoWaitUntil { controller.snapshot.phase == .done }
        #expect(controller.snapshot.phase == .done)
        #expect(sends == 1)
    }

    @MainActor
    @Test func approvalResolveRequiresID() {
        let state = AppState(defaults: UserDefaults(suiteName: "ceo-approval-\(UUID().uuidString)")!)
        let result = AppActionRouter.shared.ceoResolveApproval(params: ["approved": true])
        #expect(result["ok"] as? Bool == false)
        _ = state
    }
}
