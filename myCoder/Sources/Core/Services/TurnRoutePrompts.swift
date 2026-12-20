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
    package static func input(role: ModelRole, request: String, artifacts: [ModelRole: String]) -> String {
        var sections: [String] = [role.roleDescription, "User request:\n\(request)"]
        for dependency in dependencies(for: role) {
            if let artifact = artifacts[dependency]?.trimmingCharacters(in: .whitespacesAndNewlines), !artifact.isEmpty {
                sections.append("\(dependency.displayName) result:\n\(artifact)")
            }
        }
        sections.append(roleRule(role))
        return sections.joined(separator: "\n\n")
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
    private static func roleRule(_ role: ModelRole) -> String {
        switch role {
        case .dispatch:
            return #"Return only JSON: {"branches":["code"|"text"|"web"|"image"],"needsPlan":true|false}"#
        case .planning:
            return "Return a concrete implementation plan with acceptance criteria. Do not modify files."
        case .research:
            return "Summarize only supplied evidence and missing information. Do not invent file contents."
        case .execution:
            return "Implement the requested work using the plan and evidence. Report only actions actually completed."
        case .review:
            return #"Return only JSON: {"issues":["specific problem"],"complete":true|false}"#
        case .correction:
            return "Fix every concrete review finding or explain exactly why a finding cannot be fixed."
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
