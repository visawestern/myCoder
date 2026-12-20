import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Служебные запросы вне окна чата")
struct TurnSupportModelsTests {
    @Test("Аудит отката сохраняет раздельные инструкции и факты")
    func rollback() async throws {
        let models = TurnSupportModels { messages, policy in
            #expect(policy == .standard)
            #expect(messages == [.init(role: "system", content: "audit"),
                                 .init(role: "user", content: "evidence")])
            return "verdict"
        }
        let text = try await models.rollbackAuditor("audit", "evidence")
        #expect(text == "verdict")
    }

    @Test("Проверка цели получает ответ ассистента и учитывает решение проверяющего")
    func goal() async {
        let models = TurnSupportModels { messages, policy in
            #expect(policy == .standard)
            #expect(messages.map(\.role) == ["system", "user"])
            #expect(messages.last?.content.contains("result-123") == true)
            return #"{"complete": false, "notDone": ["missing-123"], "reason": "missing-123"}"#
        }
        let goal = UserGoal(title: "Goal", plan: [])
        let outcome = await models.goalVerifier.verify(
            goal: goal, lastAssistantText: "result-123", language: .russian)
        #expect(outcome.verdict.notDone == ["missing-123"])
        #expect(outcome.continuation != nil)
        let completed = UserGoal(title: "Goal", plan: [.init(title: "Step", status: .done)])
        let verified = await models.goalVerifier.verify(
            goal: completed, lastAssistantText: "result-123", language: .russian)
        #expect(verified.verdict.complete)
        #expect(verified.verdict.notDone.isEmpty)
        #expect(verified.continuation == nil)
    }

    @Test("Техническое задание не смешивает задачу с форматом модулей")
    func specification() async throws {
        let models = TurnSupportModels { messages, policy in
            #expect(policy == .standard)
            #expect(messages.map(\.role) == ["system", "user"])
            #expect(messages.first?.content.contains("## MOD-ID") == true)
            #expect(messages.last?.content == "Implement it")
            return "specification"
        }
        let spec = try await models.specification("Implement it")
        #expect(spec == "specification")
    }

    @Test("Совет ротации ограничивает ошибку и допускает сбой советчика")
    func rotation() async {
        let models = TurnSupportModels { messages, policy in
            #expect(policy == .rotation)
            #expect(messages.map(\.role) == ["user"])
            #expect(messages.first?.content.contains("model-123") == true)
            #expect(messages.first?.content.contains(String(repeating: "x", count: 800)) == true)
            #expect(messages.first?.content.contains("tail-123") == false)
            return "SWITCH"
        }
        let advice = await models.rotationAdvice(model: "model-123", error: String(repeating: "x", count: 800) + "tail-123")
        #expect(advice == .switchModel)
        let offline = TurnSupportModels { _, _ in throw URLError(.notConnectedToInternet) }
        let fallback = await offline.rotationAdvice(model: "model-123", error: "error")
        #expect(fallback == nil)
    }

    @Test("В одиночном режиме планировщик не отправляет запрос роли, для ролей важна модель")
    func routing() async throws {
        let context = RoleTransportContext(customProviders: [], localProviders: [], serverProviders: [],
                                           serverConnected: false, serverPort: 0, agentMode: .build)
        let primary = ModelAssignment(providerID: "", modelID: "")
        let single = RoleJournaledRequest.planningTransport(
            configuration: .init(), primary: primary, context: context, sessionID: nil, journal: { _ in })
        #expect(single == nil)
        let planning = RoleJournaledRequest.planningTransport(
            configuration: .init(mode: .perRole), primary: primary, context: context, sessionID: nil, journal: { _ in })
        let plan = try #require(planning)
        await #expect(throws: ModelRoutingError.missingAssignment(role: .planning)) {
            try await plan([.init(role: "user", content: "test")])
        }
        let compact = RoleJournaledRequest.compactionTransport(
            configuration: .init(), primary: primary, context: context, sessionID: nil, journal: { _ in })
        await #expect(throws: ModelRoutingError.missingAssignment(role: .compaction)) {
            try await compact("test")
        }
    }

    @Test("MiMo запускает продолжение только для необработанного текстового вызова")
    func serverTools() {
        let text = """
        ```tool
        {"name":"read_file","args":{"path":"README.md"}}
        ```
        """
        let info = MimoMessageInfo(id: nil, role: "assistant", agent: nil,
                                   modelID: nil, providerID: nil, variant: nil, model: nil)
        let call = MimoMessagePart.toolInvocation(toolName: "read_file", input: nil, result: "done", callID: "1")
        let pending = MimoMessageResponse(info: info, parts: [.text(text)])
        let handled = MimoMessageResponse(info: info, parts: [.text(text), call])
        let reply = MimoMessageResponse(info: info, parts: [.text("done")])
        #expect(SessionModelTurn.loopInput(from: []) == nil)
        #expect(SessionModelTurn.loopInput(from: [pending]) == text)
        #expect(SessionModelTurn.loopInput(from: [handled]) == nil)
        #expect(SessionModelTurn.loopInput(from: [pending, reply]) == nil)
    }
}
