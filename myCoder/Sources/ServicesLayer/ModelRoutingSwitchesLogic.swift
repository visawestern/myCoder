import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure edits behind the router panel's switches (owner 2026-12-13): router
/// on/off, which roles of the chain run, the "planner + executor" preset,
/// role tools on/off and the model rotation list.
package enum ModelRoutingSwitchesLogic {
    /// - Input: точка отпускания и рамки строк в координатах списка, текущая длина цепочки.
    /// - Output: индекс строки под указателем или nil за пределами списка.
    /// - What: учитывает разную высоту строк и игнорирует старые рамки после удаления модели.
    /// - Dependencies: CGRect.
    package static func dropIndex(_ point: CGPoint, frames: [Int: CGRect], count: Int) -> Int? {
        (0..<count).first { frames[$0]?.insetBy(dx: 0, dy: -3).contains(point) == true }
    }

    /// - Input: цепочка, начало и конец жеста в координатах списка и рамки резервов.
    /// - Output: новый порядок либо nil, если ни одну модель перемещать не нужно.
    /// - What: закреплённая строка основной модели и кнопки вне списка не участвуют в переносе.
    /// - Dependencies: dropIndex, movingInRotation.
    package static func movingByDrag(_ configuration: ModelRoutingConfiguration,
                                     from start: CGPoint, to end: CGPoint,
                                     frames: [Int: CGRect]) -> ModelRoutingConfiguration? {
        let count = configuration.rotation.count
        guard let from = dropIndex(start, frames: frames, count: count),
              let to = dropIndex(end, frames: frames, count: count),
              from != to else { return nil }
        return movingInRotation(configuration, from: from, to: to)
    }

    /// - Input: captured active primary, configured backups.
    /// - Output: a fixed display row if none of the editable rows is the primary.
    /// - What: shows the otherwise absent first model without changing backup ranks.
    /// - Dependencies: sameModel.
    package static func standalonePrimary(_ primary: ModelAssignment?,
                                          backups: [ModelAssignment]) -> ModelAssignment? {
        guard let primary, !backups.contains(where: { sameModel($0, primary) }) else { return nil }
        return primary
    }

    /// Roles the panel lets the owner switch: every role a Build chain can
    /// run (correction follows review, so it has no switch of its own).
    package static let switchableRoles: [ModelRole] = [.dispatch, .planning, .research, .execution, .review, .finalResponse]

    /// Roles that stay on in the "planner + executor" preset.
    package static let plannerAndExecutor: Set<ModelRole> = [.planning, .execution]

    /// - Input: конфигурация, true — роутер включён.
    /// - Output: конфигурация с режимом «по ролям» или «одна модель».
    /// - What: выключение роутера не стирает назначения ролей.
    /// - Dependencies: `ModelRoutingConfiguration.changingMode`.
    package static func settingRouter(_ configuration: ModelRoutingConfiguration, on: Bool) -> ModelRoutingConfiguration {
        configuration.changingMode(to: on ? .perRole : .single)
    }

    /// - Input: конфигурация, роль, включить или выключить.
    /// - Output: новая конфигурация; список nil, когда включены все роли.
    /// - What: переключает одну роль цепочки.
    /// - Dependencies: `ModelRoutingConfiguration.enabledRoles`.
    package static func settingRole(_ configuration: ModelRoutingConfiguration,
                            _ role: ModelRole,
                            enabled: Bool) -> ModelRoutingConfiguration {
        var copy = configuration
        var roles = configuration.enabledRoles ?? Set(ModelRole.allCases)
        if enabled { roles.insert(role) } else { roles.remove(role) }
        copy.enabledRoles = roles == Set(ModelRole.allCases) ? nil : roles
        return copy
    }

    /// - Input: конфигурация. - Output: в цепочке только планировщик и исполнитель.
    /// - What: остальные роли цепочки выключены; роли вне цепочки
    ///   (сжатие, зрение, вызов инструментов) остаются включёнными.
    /// - Dependencies: `switchableRoles`.
    package static func applyingPlannerAndExecutor(_ configuration: ModelRoutingConfiguration) -> ModelRoutingConfiguration {
        var copy = configuration
        let off = Set(switchableRoles).subtracting(plannerAndExecutor).union([.correction])
        copy.enabledRoles = Set(ModelRole.allCases).subtracting(off)
        return copy
    }

    /// - Input: конфигурация. - Output: все роли включены.
    /// - What: сброс переключателей ролей. - Dependencies: нет.
    package static func enablingAllRoles(_ configuration: ModelRoutingConfiguration) -> ModelRoutingConfiguration {
        var copy = configuration
        copy.enabledRoles = nil
        return copy
    }

    /// - Input: роль, режим агента. - Output: true — выключить нельзя.
    /// - What: шаг, без которого режим не работает (исполнитель или план).
    /// - Dependencies: `TurnRouteGraph.mandatoryRoles`.
    package static func isLocked(_ role: ModelRole, agentMode: AgentMode) -> Bool {
        TurnRouteGraph.mandatoryRoles(agentMode: agentMode).contains(role)
    }

    /// - Input: конфигурация, модель. - Output: модель в конце списка ротации.
    /// - What: пустая модель и повтор не добавляются.
    /// - Dependencies: `ModelAssignment.isComplete`.
    package static func addingToRotation(_ configuration: ModelRoutingConfiguration,
                                 _ assignment: ModelAssignment) -> ModelRoutingConfiguration {
        var copy = configuration
        guard assignment.isComplete,
              !copy.rotation.contains(where: { sameModel($0, assignment) }) else { return copy }
        copy.rotation.append(assignment)
        return copy
    }

    /// - Input: конфигурация, позиция. - Output: список без этой модели.
    /// - What: позиция вне списка ничего не меняет. - Dependencies: нет.
    package static func removingFromRotation(_ configuration: ModelRoutingConfiguration, at index: Int) -> ModelRoutingConfiguration {
        var copy = configuration
        guard copy.rotation.indices.contains(index) else { return copy }
        copy.rotation.remove(at: index)
        return copy
    }

    /// - Input: конфигурация, позиция. - Output: модель на шаг выше в очереди.
    /// - What: порядок списка — порядок переключения. - Dependencies: нет.
    package static func movingUpInRotation(_ configuration: ModelRoutingConfiguration, at index: Int) -> ModelRoutingConfiguration {
        var copy = configuration
        guard index > 0, copy.rotation.indices.contains(index) else { return copy }
        copy.rotation.swapAt(index, index - 1)
        return copy
    }

    /// - Input: конфигурация и позиции «откуда»/«куда» (перетаскивание).
    /// - Output: список с перемещённой моделью; неверные позиции — без изменений.
    /// - What: порядок цепочки задаёт пользователь; первая модель приоритетная.
    /// - Dependencies: нет.
    package static func movingInRotation(_ configuration: ModelRoutingConfiguration,
                                         from: Int, to: Int) -> ModelRoutingConfiguration {
        var copy = configuration
        guard from != to,
              copy.rotation.indices.contains(from),
              copy.rotation.indices.contains(to) else { return copy }
        let item = copy.rotation.remove(at: from)
        copy.rotation.insert(item, at: to)
        return copy
    }

    /// - Input: две модели. - Output: true — тот же провайдер и модель.
    /// - What: параметры вызова не делают модель другой. - Dependencies: нет.
    package static func sameModel(_ lhs: ModelAssignment, _ rhs: ModelAssignment) -> Bool {
        lhs.providerID == rhs.providerID && lhs.modelID == rhs.modelID
    }
}
