import Foundation
import Testing
@testable import MyCoderCore

/// Переключатели роутера (владелец 2026-12-13): какие роли включены, роль
/// «Вызов инструментов», обратная совместимость сохранённых настроек.
///
/// Входы: конфигурации и графы в памяти. Выходы: проверки цепочки и JSON.
@Suite("Router switches — enabled roles, mandatory roles, back-compat")
struct RoleSwitchesTests {

    @Test("Old saved settings decode with every role on, tools on, no rotation")
    func decodesOldSettings() throws {
        let old = ModelRoutingConfiguration(mode: .perRole,
                                            assignments: [.execution: ModelAssignment(providerID: "p", modelID: "m")])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json.removeValue(forKey: "enabledRoles")
        json.removeValue(forKey: "rolesUseTools")
        json.removeValue(forKey: "rotation")
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ModelRoutingConfiguration.self, from: data)
        #expect(decoded.mode == .perRole)
        #expect(decoded.assignments[.execution]?.modelID == "m")
        #expect(decoded.enabledRoles == nil)
        #expect(decoded.rolesUseTools)
        #expect(decoded.rotation.isEmpty)
        #expect(ModelRole.allCases.allSatisfy { decoded.isRoleEnabled($0) })
    }

    @Test("New fields survive a round trip and a mode switch")
    func roundTrip() throws {
        let rotation = [ModelAssignment(providerID: "or", modelID: "a"), ModelAssignment(providerID: "or", modelID: "b")]
        let config = ModelRoutingConfiguration(mode: .perRole, enabledRoles: [.planning, .execution],
                                               rolesUseTools: false, rotation: rotation)
        let decoded = try JSONDecoder().decode(ModelRoutingConfiguration.self, from: JSONEncoder().encode(config))
        #expect(decoded == config)
        let single = config.changingMode(to: .single)
        #expect(single.enabledRoles == [.planning, .execution])
        #expect(single.rotation == rotation)
        #expect(!single.rolesUseTools)
    }

    @Test("Planner + executor only: the build chain keeps just those two")
    func plannerAndExecutorOnly() {
        let config = ModelRoutingConfiguration(mode: .perRole, enabledRoles: [.planning, .execution])
        let graph = TurnRouteGraph.build(agentMode: .build, disabledRoles: config.disabledRoles)
        #expect(graph.initialRoles == [.planning, .execution])
    }

    @Test("The working step can't be switched off; a needed vision step stays")
    func mandatoryRolesStay() {
        let everythingOff = Set(ModelRole.allCases)
        #expect(TurnRouteGraph.build(agentMode: .build, disabledRoles: everythingOff).initialRoles == [.execution])
        #expect(TurnRouteGraph.build(agentMode: .plan, disabledRoles: everythingOff).initialRoles == [.planning])
        let withImages = TurnRouteGraph.build(agentMode: .compose, hasImages: true,
                                              mainSupportsVision: false, disabledRoles: everythingOff)
        #expect(withImages.initialRoles == [.vision, .execution])
    }

    @Test("Without a final-response step the plan text is the answer")
    func planIsTheAnswer() async throws {
        let primary = ModelAssignment(providerID: "p", modelID: "m")
        let graph = TurnRouteGraph.build(agentMode: .plan, disabledRoles: [.finalResponse])
        let runner = TurnRouteRunner(configuration: ModelRoutingConfiguration(mode: .perRole),
                                     primary: primary, graph: graph)
        let report = try await runner.run(sessionID: nil, request: "r") { role, _, _ in
            ModelRoleResult(text: "plan from \(role.rawValue)")
        }
        #expect(report.finalText == "plan from planning")
    }

    @Test("Tool-call role has a name, card and prompt rule")
    func toolCallRole() {
        #expect(ModelRole.toolCall.displayName == "Tool calls")
        #expect(ModelRoutingInfoTopic.role(.toolCall).lines.count == 3)
        #expect(TurnRoutePrompts.input(role: .toolCall, request: "x", artifacts: [:]).contains("exactly one tool call"))
    }
}
