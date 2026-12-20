import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// API-покрытие режимов контекста и черновика чата: переключение режима,
/// чтение/запись черновика через роутер, каталог содержит новые действия.
@MainActor
@Suite("AppActionRouter — context mode and chat draft actions")
struct AppActionRouterModeDraftTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("mode-draft"))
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
        if state.environment.internalModels.models.isEmpty {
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
        // Черновик пишется update-only в существующую строку сессии (F-R5-10).
        try DatabaseManager.shared.insertSession(id: id, projectId: "p", title: "T", directory: "/tmp/p")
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

    @Test("session.draft отклоняет запись в отсутствующую сессию")
    func sessionDraftRefusesMissingSession() async throws {
        let state = makeState()
        let id = "missing-draft-\(UUID().uuidString)"
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "session.draft", params: ["id": id, "text": "rejected"], appState: state)
            Issue.record("session.draft falsely confirmed a zero-row write")
        } catch AppActionError.failed {
            // Ожидаемый отказ, когда UPDATE не нашёл сессию.
        }
    }

    @Test("каталог содержит новые действия управления")
    func catalogCoversNewActions() {
        let names = Set(AppActionRouter.catalog.compactMap { $0["name"] as? String })
        for expected in ["app.contextMode.set", "internalModel.list", "internalModel.add",
                         "internalModel.remove", "git.pr.create", "goal.edit", "session.draft",
                         "composer.input", "approval.list", "question.answer"] {
            #expect(names.contains(expected), "каталог: нет \(expected)")
        }
    }

    @Test("composer.input постит уведомление живому композеру с текстом и вложениями")
    func composerInputPostsNotification() async throws {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Composer probe")
        state.selectSession(session)

        final class Box: @unchecked Sendable {
            var info: [AnyHashable: Any]?
            let lock = NSLock()
        }
        let box = Box()
        let token = NotificationCenter.default.addObserver(
            forName: .composerInputRequested, object: nil, queue: nil) { note in
            box.lock.withLock { box.info = note.userInfo }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let result = try await AppActionRouter.shared.perform(
            action: "composer.input",
            params: [
                "text": "привет",
                "images": [["base64": "AQI=", "mimeType": "image/png"]],
                "files": [["name": "a.swift", "type": "SWIFT", "path": "/tmp/a.swift"]]
            ],
            appState: state)
        #expect(result["applied"] as? Bool == true)
        #expect(result["sessionId"] as? String == session.id)
        let info = box.lock.withLock { box.info }
        #expect(info?["text"] as? String == "привет")
        #expect(info?["mode"] as? String == "append")
        #expect((info?["images"] as? [[String: Any]])?.count == 1)
        #expect((info?["files"] as? [[String: Any]])?.count == 1)
    }

    @Test("composer.input без текста и вложений отклоняется")
    func composerInputRequiresContent() async {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Composer empty")
        state.selectSession(session)
        do {
            _ = try await AppActionRouter.shared.perform(
                action: "composer.input", params: [:], appState: state)
            Issue.record("пустой composer.input должен отклоняться")
        } catch {
            #expect(error.localizedDescription.contains("text"))
        }
    }

    @Test("question.answer постит ответы живому обработчику вопросов")
    func questionAnswerPostsNotification() async throws {
        let state = makeState()
        final class Box: @unchecked Sendable {
            var answers: [[String]]?
            let lock = NSLock()
        }
        let box = Box()
        let token = NotificationCenter.default.addObserver(
            forName: .submitPlanQuestionAnswers, object: nil, queue: nil) { note in
            box.lock.withLock { box.answers = note.userInfo?["answers"] as? [[String]] }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let result = try await AppActionRouter.shared.perform(
            action: "question.answer",
            params: ["answers": [["opt-a"], ["opt-b", "opt-c"]]],
            appState: state)
        #expect(result["submitted"] as? Bool == true)
        #expect(result["count"] as? Int == 2)
        let answers = box.lock.withLock { box.answers }
        #expect(answers == [["opt-a"], ["opt-b", "opt-c"]])
    }

    @Test("ChatPanelView обрабатывает composerInputRequested в живом композере")
    func chatPanelHandlesComposerInput() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("composerInputRequested"))
        #expect(source.contains("handleComposerInput"))
        #expect(source.contains("messageText += text"))
    }
}
