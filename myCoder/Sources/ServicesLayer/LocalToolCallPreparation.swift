import Foundation

import MyCoderCore

/// Подготовка локальных вызовов к решению (книга, п. 3.1): проверка
/// аргументов, отказ режима plan, жёсткий запрет хоста и карточка одобрения.
/// Чистая логика без вью — её читает `LocalTurnToolRuntime`.
package enum LocalToolCallPreparation {

    /// Подготавливает локальные tool-вызовы: валидация, denial для
    /// read-only режимов, approval для требующих доступа.
    ///
    /// Вход: вызовы, модельный контекст, корень проекта, уровень доступа,
    /// режим агента, «ход читал внешний источник» (п. 8.2). Выход: `[PreparedLocalToolCall]`.
    /// Зависимости: `WebToolProtocolEmulator`, `PlanModeToolPolicy`,
    /// `WebToolAccessGate`, `OutOfProjectAccessLogic`.
    /// - Input: `calls` — [WebToolCall], `modelContext` — String, `projectRoot` — String, `accessLevel` — AccessLevel, `agentMode` — AgentMode, `afterExternalRead` — Bool
    /// - Output: [PreparedLocalToolCall]
    /// - What: Подготавливает локальные tool-вызовы: валидация, denial для read-only режимов, approval для требующих доступа.
    /// - Dependencies: `WebToolCall`, `AccessLevel`, `AgentMode`, `PreparedLocalToolCall`, `WebToolProtocolEmulator.validate`, `MCPToolCalling` (рантайм исполнителя), `PlanModeToolPolicy`, `WebToolAccessGate`
    package static func prepare(
        _ calls: [WebToolCall],
        modelContext: String,
        projectRoot: String,
        projectSearchScope: ProjectContinuationEvidence.ProjectSearchScope? = nil,
        accessLevel: AccessLevel,
        agentMode: AgentMode, afterExternalRead: Bool = false,
        mcp: (any MCPToolCalling)?
    ) -> [PreparedLocalToolCall] {
        calls.map { call in
            let callID = UUID().uuidString
            var validationError = WebToolProtocolEmulator.validate(
                call, projectRoot: projectRoot, accessLevel: accessLevel
            )
            if call.arguments["__mycoder_truncated"] == "1", validationError == nil {
                validationError = .incompleteJSON
            }
            // MCP-тул подключённого рантайма — не «неизвестный»: валидацию
            // встроенной таблицы он не проходит по определению, решение по
            // нему принимает гейт доступа ниже (mcp__ → requireApproval).
            if case .unknownTool = validationError,
               mcp?.mcpDescriptor(
                   forQualifiedName: WebToolProtocolEmulator.canonicalized(call).name) != nil {
                validationError = nil
            }
            // Plan/Compose modes are read-only: mutating tools are refused
            // right away, without a security prompt (user directive
            // 2026-10-30, extended to compose 2026-11-05).
            var denialReason: String?
            if case .deny(let reason) = PlanModeToolPolicy.decision(
                for: call, mode: agentMode
            ) {
                denialReason = reason
            }
            let permission = WebToolAccessGate.permission(
                for: call, accessLevel: accessLevel, projectRoot: projectRoot,
                projectSearchScope: projectSearchScope, afterExternalRead: afterExternalRead
            )
            if case .blocked(let reason) = permission, denialReason == nil {
                // Hard host policy (git through the shell): return the reason
                // to the model, never show an approval card for it.
                denialReason = reason
            }
            var approval: PendingToolApproval?
            if case .pathEscapesProject(let path) = validationError {
                // The path lies outside the project folder. The user is asked
                // for access instead of dead-ending the call with a validation
                // error the model can only apologize about.
                approval = PendingToolApproval(
                    callID: callID,
                    tool: call.name,
                    message: OutOfProjectAccessLogic.approvalMessage(
                        tool: call.name,
                        path: path,
                        projectRoot: projectRoot
                    ),
                    accessGrant: OutOfProjectAccessLogic.grantRoot(forPath: path),
                    requiresUserVerdict: true
                )
            } else if validationError == nil,
                      denialReason == nil,
                      !PlanModeToolPolicy.bypassesApproval(for: call, mode: agentMode),
                      permission == .requireApproval {
                let details = WebToolApprovalDetails(
                    call: call,
                    projectRoot: projectRoot,
                    modelContext: modelContext
                )
                approval = PendingToolApproval(
                    callID: callID,
                    tool: call.name,
                    message: details.formattedMessage,
                    isDestructive: details.isDestructive, requiresUserVerdict: afterExternalRead
                )
            }
            return PreparedLocalToolCall(
                call: call,
                callID: callID,
                validationError: validationError,
                approval: denialReason == nil ? approval : nil,
                denialReason: denialReason
            )
        }
    }
}
