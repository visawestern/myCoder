import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Кнопки панели роутера (владелец 2026-12-13): роутер вкл/выкл, роли
/// цепочки, набор «Планировщик + исполнитель», список ротации моделей.
///
/// Входы: конфигурации в памяти. Выходы: проверки правок и цепочки хода.
@Suite("Router panel switches — router, roles, preset, rotation")
struct ModelRoutingSwitchesLogicTests {

    private let a = ModelAssignment(providerID: "openrouter", modelID: "a")
    private let b = ModelAssignment(providerID: "openrouter", modelID: "b")

    @Test("Router off keeps the role models, router on brings them back")
    func routerSwitch() {
        let config = ModelRoutingConfiguration(mode: .perRole, assignments: [.planning: a])
        let off = ModelRoutingSwitchesLogic.settingRouter(config, on: false)
        #expect(off.mode == .single)
        #expect(off.assignments[.planning] == a)
        #expect(ModelRoutingSwitchesLogic.settingRouter(off, on: true).mode == .perRole)
    }

    @Test("Switching a role off and on returns to the all-on state")
    func roleSwitch() {
        let base = ModelRoutingConfiguration(mode: .perRole)
        let off = ModelRoutingSwitchesLogic.settingRole(base, .research, enabled: false)
        #expect(!off.isRoleEnabled(.research))
        #expect(off.isRoleEnabled(.planning))
        let on = ModelRoutingSwitchesLogic.settingRole(off, .research, enabled: true)
        #expect(on.enabledRoles == nil)
    }

    @Test("Planner + executor preset gives exactly that chain in Build mode")
    func preset() {
        let config = ModelRoutingSwitchesLogic.applyingPlannerAndExecutor(ModelRoutingConfiguration(mode: .perRole))
        let chain = TurnRouteGraph.build(agentMode: .build, disabledRoles: config.disabledRoles).initialRoles
        #expect(chain == [.planning, .execution])
        // Roles outside the chain stay on.
        #expect(config.isRoleEnabled(.compaction))
        #expect(config.isRoleEnabled(.toolCall))
        #expect(ModelRoutingSwitchesLogic.enablingAllRoles(config).enabledRoles == nil)
    }

    @Test("The working role of a mode is locked")
    func locked() {
        #expect(ModelRoutingSwitchesLogic.isLocked(.execution, agentMode: .build))
        #expect(ModelRoutingSwitchesLogic.isLocked(.planning, agentMode: .plan))
        #expect(!ModelRoutingSwitchesLogic.isLocked(.review, agentMode: .build))
    }

    @Test("Rotation list: add without duplicates, reorder, remove")
    func rotation() {
        var config = ModelRoutingConfiguration()
        config = ModelRoutingSwitchesLogic.addingToRotation(config, a)
        config = ModelRoutingSwitchesLogic.addingToRotation(config, b)
        config = ModelRoutingSwitchesLogic.addingToRotation(config, a)
        config = ModelRoutingSwitchesLogic.addingToRotation(config, ModelAssignment(providerID: "", modelID: ""))
        #expect(config.rotation == [a, b])
        config = ModelRoutingSwitchesLogic.movingUpInRotation(config, at: 1)
        #expect(config.rotation == [b, a])
        #expect(ModelRoutingSwitchesLogic.movingUpInRotation(config, at: 0).rotation == [b, a])
        config = ModelRoutingSwitchesLogic.removingFromRotation(config, at: 0)
        #expect(config.rotation == [a])
        #expect(ModelRoutingSwitchesLogic.removingFromRotation(config, at: 5).rotation == [a])
    }

    @Test("Перетаскивание меняет порядок цепочки, неверные позиции ничего не ломают")
    func movingInRotationByDrag() {
        var config = ModelRoutingConfiguration()
        let a = ModelAssignment(providerID: "p", modelID: "a")
        let b = ModelAssignment(providerID: "p", modelID: "b")
        let c = ModelAssignment(providerID: "p", modelID: "c")
        config.rotation = [a, b, c]
        #expect(ModelRoutingSwitchesLogic.movingInRotation(config, from: 2, to: 0).rotation == [c, a, b])
        #expect(ModelRoutingSwitchesLogic.movingInRotation(config, from: 0, to: 2).rotation == [b, c, a])
        #expect(ModelRoutingSwitchesLogic.movingInRotation(config, from: 1, to: 1).rotation == [a, b, c])
        #expect(ModelRoutingSwitchesLogic.movingInRotation(config, from: 5, to: 0).rotation == [a, b, c])
    }

    @Test("Ротация учитывает высоту строк и отмену переноса за пределами цепочки")
    func dropLocation() {
        let frames = [0: CGRect(x: 0, y: 0, width: 320, height: 24),
                      1: CGRect(x: 0, y: 30, width: 320, height: 48),
                      2: CGRect(x: 0, y: 84, width: 320, height: 24)]
        #expect(ModelRoutingSwitchesLogic.dropIndex(CGPoint(x: 10, y: 70), frames: frames, count: 3) == 1)
        #expect(ModelRoutingSwitchesLogic.dropIndex(CGPoint(x: 10, y: 90), frames: frames, count: 2) == nil)
        #expect(ModelRoutingSwitchesLogic.dropIndex(CGPoint(x: 330, y: 70), frames: frames, count: 3) == nil)
    }

    @Test("Перенос за ручку между разновысокими строками не захватывает закреплённую модель")
    func dragAcrossRows() {
        var config = ModelRoutingConfiguration()
        let c = ModelAssignment(providerID: "other", modelID: "b")
        config.rotation = [a, b, c]
        let frames = [0: CGRect(x: 0, y: 40, width: 320, height: 24),
                      1: CGRect(x: 0, y: 70, width: 320, height: 54),
                      2: CGRect(x: 0, y: 130, width: 320, height: 24)]
        let start = CGPoint(x: 8, y: 138)
        let end = CGPoint(x: 9, y: 79)
        let moved = ModelRoutingSwitchesLogic.movingByDrag(config, from: start, to: end, frames: frames)
        #expect(moved?.rotation == [a, c, b])
        let reversed = ModelRoutingSwitchesLogic.movingByDrag(config, from: end, to: start, frames: frames)
        #expect(reversed?.rotation == [a, c, b])
        for invalid in [CGPoint(x: 8, y: 12), CGPoint(x: -10, y: 138), end] {
            #expect(ModelRoutingSwitchesLogic.movingByDrag(config, from: invalid, to: end, frames: frames) == nil)
        }
        config.rotation.removeLast()
        #expect(ModelRoutingSwitchesLogic.movingByDrag(config, from: start, to: end, frames: frames) == nil)
    }
}
