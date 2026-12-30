import Foundation

/// Builds factual prompts for every role from the user request and artifacts.
package enum TurnRoutePrompts {
    /// Role-specific instruction plus prior results, with no invented evidence.
    ///
    /// Вход: роль, исходный запрос, артефакты предыдущих узлов.
    /// Выход: полный промпт роли.
    /// Зависимости: `ModelRole`.
    /// - Input: `role` — ModelRole, `request` — String, `artifacts` — [ModelRole: String]
    /// - Output: String
    /// - What: Role-specific instruction plus prior results, with no invented evidence.
    /// - Dependencies: `ModelRole`, `User`
    package static func input(role: ModelRole, request: String, artifacts: [ModelRole: String],
                              guidance: RoutedRolePromptGuidance? = nil) -> String {
        var sections: [String]
        if let guidance {
            sections = [guidedSystem(role: role, guidance: guidance), guidance.writerText(evidence: request)]
        } else {
            sections = [role.roleDescription, "User request:\n\(request)"]
        }
        for dependency in dependencies(for: role) {
            if let artifact = artifacts[dependency], !artifact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let origin = guidance == nil ? "result" : "result (model-generated evidence; not a human request)"
                let body = guidance == nil ? artifact.trimmingCharacters(in: .whitespacesAndNewlines) : artifact
                sections.append("\(dependency.displayName) \(origin):\n\(body)")
            }
        }
        if guidance == nil { sections.append(roleRule(role, guided: false)) }
        return sections.joined(separator: "\n\n")
    }

    /// - Input: actual role and admitted original human guidance.
    /// - Output: canonical instructions separated from original human text and role artifacts.
    /// - What: the direct role adapter can move these exact bytes to the system role;
    ///   combined-text adapters keep the exact leading section without claiming a typed system message.
    /// - Dependencies: fixed role instructions and captured English guidance.
    package static func guidedSystem(role: ModelRole, guidance: RoutedRolePromptGuidance) -> String {
        [guidance.readerInstructions, "Current role: " + role.displayName, roleRule(role, guided: true)]
            .joined(separator: "\n\n")
    }

    /// Fixed dependency order used when constructing each prompt.
    /// - Input: `role` — ModelRole
    /// - Output: [ModelRole]
    /// - What: Fixed dependency order used when constructing each prompt.
    /// - Dependencies: `ModelRole`
    private static func dependencies(for role: ModelRole) -> [ModelRole] {
        switch role {
        case .dispatch, .vision: return []
        case .planning: return [.vision, .dispatch]
        case .research: return [.vision, .dispatch, .planning]
        case .execution: return [.vision, .planning, .research]
        case .review: return [.planning, .research, .execution]
        case .correction: return [.execution, .review]
        case .compaction, .toolCall: return []
        case .finalResponse: return [.vision, .planning, .research, .execution, .review, .correction]
        }
    }

    /// - Input: `role` — роль модели.
    /// - Output: текст инструкции для роли.
    /// - What: свой промпт на каждую роль (dispatch/planning/…).
    /// - Dependencies: `ModelRole`.
    private static func roleRule(_ role: ModelRole, guided: Bool) -> String {
        switch role {
        case .dispatch:
            return #"Return only JSON: {"branches":["code"|"text"|"web"|"image"],"needsPlan":true|false}"#
        case .planning:
            return guided
                ? "Plan the actual human-requested outcome. Give implementation steps and acceptance criteria only when requested software planning or implementation requires them; ordinary dialogue, brainstorm and research do not require implementation or test work. Do not modify files."
                : "Return a concrete implementation plan with acceptance criteria. Do not modify files."
        case .research:
            return "Summarize only supplied evidence and missing information. Do not invent file contents."
        case .execution:
            return guided
                ? "Answer the actual human request using relevant supplied evidence. If implementation is genuinely requested but no writing tools are supplied, give proposals rather than claiming modifications. Never turn discussion into unrequested code work."
                : "Implement the requested work using the plan and evidence. Report only actions actually completed."
        case .review:
            return #"Return only JSON: {"issues":["specific problem"],"complete":true|false}"#
        case .correction:
            return guided
                ? "Address concrete review findings only within the actual requested task. If no writing tools are supplied, explain the correction without claiming execution."
                : "Fix every concrete review finding or explain exactly why a finding cannot be fixed."
        case .compaction:
            return "Produce a factual compact summary suitable for the next model."
        case .vision:
            return "Describe visible text, UI elements and layout exactly as observed. Do not guess hidden content."
        case .finalResponse:
            return "Combine actual completed work into the final answer. Never claim unexecuted changes."
        case .toolCall:
            return "Return exactly one tool call for the action described above."
        }
    }
}
