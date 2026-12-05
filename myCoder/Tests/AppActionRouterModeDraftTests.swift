import Foundation
import Testing
@testable import myCoder

/// API-покрытие режимов контекста и черновика чата: переключение режима,
/// чтение/запись черновика через роутер, каталог содержит новые действия.
@MainActor
@Suite("AppActionRouter — context mode and chat draft actions")
struct AppActionRouterModeDraftTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(
            suiteName: "mode-draft-\(UUID().uuidString)")!)
    }

    @Test("app.contextMode.set принимает обычный режим без внутренней модели")
    func contextModeNormalWithoutModel() async throws {
        let state = makeState()
        let result = try await AppActionRouter.shared.perform(
            action: "app.contextMode.set", params: ["mode": "normal"], appState: state)
        #expect(result["contextMode"] as? String == "normal")
        #expect(state.contextMode == .normal)
    }

    @Test("app.contextMode.set отклоняет оркестратор без внутренней модели и мусорный режим")
    func contextModeGatedWithoutModel() async {
        let state = makeState()
        // В тестовом окружении INTERNAL-моделей может и не быть; если стор
        // непуст, гейт законно пропускает — тогда проверяем только мусор.
        if InternalModelStore.shared.models.isEmpty {
            do {
                _ = try await AppActionRouter.shared.perform(
                    action: "app.contextMode.set", params: ["mode": "orchestrator"], appState: state)
                Issue.record("orchestrator без внутренней модели должен отклоняться")
            } catch {
                #expect(error.localizedDescription.contains("internal model"))
            }
        }
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "app.contextMode.set", params: ["mode": "bogus"], appState: state)
            Issue.record("мусорный режим должен отклоняться")
        } catch {
            #expect(error.localizedDescription.contains("mode"))
        }
    }

    @Test("session.draft: запись и чтение текста через роутер")
    func sessionDraftRoundTrip() async throws {
        let state = makeState()
        let id = "draft-test-\(UUID().uuidString)"
        let written = try await AppActionRouter.shared.perform(
            action: "session.draft", params: ["id": id, "text": "черновик через API"], appState: state)
        #expect(written["text"] as? String == "черновик через API")

        let read = try await AppActionRouter.shared.perform(
            action: "session.draft", params: ["id": id], appState: state)
        #expect(read["sessionId"] as? String == id)
        #expect(read["text"] as? String == "черновик через API")
        #expect((read["images"] as? [[String: Any]])?.isEmpty == true)
        #expect((read["files"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test("каталог содержит новые действия управления")
    func catalogCoversNewActions() {
        let names = Set(AppActionRouter.catalog.compactMap { $0["name"] as? String })
        for expected in ["app.contextMode.set", "internalModel.list", "internalModel.add",
                         "internalModel.remove", "git.pr.create", "goal.edit", "session.draft"] {
            #expect(names.contains(expected), "каталог: нет \(expected)")
        }
    }
}
