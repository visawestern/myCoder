import Foundation
import Testing
@testable import myCoder

/// Dispatch-ветви `AppActionRouter.perform`, ещё не задетые helper-тестами:
/// project.finder / project.creation / toolApproval.resolve.
@MainActor
@Suite("AppActionRouter — dispatch edge-ветви")
struct AppActionRouterDispatchEdgeTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "ar-dispatch-\(UUID().uuidString)")!)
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

    @Test("project.finder.open: явный path → status opened")
    func finderWithPath() async throws {
        let state = makeState()
        let result = try await AppActionRouter.shared.perform(
            action: "project.finder.open", params: ["path": "/tmp"], appState: state
        )
        #expect(result["status"] as? String == "opened")
        #expect(result["path"] as? String == "/tmp")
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
