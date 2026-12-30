import Foundation

/// The narrow first user-directed stage transition. It is advice only;
/// actual predecessor, human row and mode/route ownership are checked by Storage/host.
package enum TaskGuidanceExplicitStageTransition: String, Codable, Hashable, Sendable {
    case requirementsToTechnicalSpecification

    /// - Input: exact fresh human text, never an assistant or reviewer result.
    /// - Output: one explicitly requested next planning deliverable or nil.
    /// - What: accept only direct unambiguous commands; do not parse model claims, examples,
    ///   negation, other-project subjects, or bare continuation as stage approval.
    /// - Dependencies: intentionally bounded literal vocabulary.
    package static func recognize(_ prompt: String) -> Self? {
        guard prompt.utf8.count <= 4096 else { return nil }
        var text = prompt.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        for prefix in ["please ", "пожалуйста, ", "пожалуйста "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        while text.last == "." || text.last == "!" { text.removeLast() }
        let commands: Set<String> = [
            "prepare the technical specification", "write the technical specification",
            "draft the technical specification", "prepare the technical specification for these requirements",
            "prepare the technical specification from the approved requirements",
            "подготовь техническое задание", "составь техническое задание", "подготовь тз", "составь тз",
            "подготовь тз по этим требованиям", "составь техническое задание по этим требованиям",
            "จัดทำข้อกำหนดทางเทคนิค", "ร่างข้อกำหนดทางเทคนิค"
        ]
        return commands.contains(text) ? .requirementsToTechnicalSpecification : nil
    }

    /// - Input: independently observed prior stage, original profile and current actual mode.
    /// - Output: exactly the next requested planning stage, or nil.
    /// - What: no automatic stage promotion, stack inference, permission or cross-profile work.
    /// - Dependencies: prior exact new-product requirements and current read-only Plan mode.
    package func destination(from prior: TaskGuidanceStageContext, mode: AgentMode,
                             priorProfile: TaskGuidanceProfile) -> TaskGuidanceStageContext? {
        guard self == .requirementsToTechnicalSpecification, mode == .plan,
              priorProfile == .projectArchitecture, prior.scope == .newProduct,
              prior.stage == .requirements else { return nil }
        return .init(scope: prior.scope, stage: .technicalSpecification,
            saasInScope: prior.saasInScope, stackChangeInScope: prior.stackChangeInScope,
            workloadInScope: prior.workloadInScope, interfaceInScope: prior.interfaceInScope,
            dependenciesVerified: prior.dependenciesVerified)
    }

    /// - Input: freshly selected context, mode and exact new human text.
    /// - Output: applicability only; the caller still validates the physical prior task.
    /// - What: rederive the allowed explicit command and destination, no arbitrary stage injection.
    /// - Dependencies: literal command and read-only stage.
    package func permitsDestination(_ stage: TaskGuidanceStageContext, mode: AgentMode, prompt: String) -> Bool {
        Self.recognize(prompt) == self && mode == .plan && stage.scope == .newProduct
            && stage.stage == .technicalSpecification
    }
}
