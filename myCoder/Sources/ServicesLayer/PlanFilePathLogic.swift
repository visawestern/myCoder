import Foundation

import MyCoderCore
import MyCoderStorage
/// Decides whether a path names a PLAN file (allowed into plan-mode memory)
/// or a project file (must stop the model and ask for Coding mode).
package enum PlanFilePathLogic {

    /// - Input: a model-supplied path (relative, absolute, or plan://).
    /// - Output: true for plan files only.
    /// - What: virtual plan:// paths always count; ordinary paths count only
    ///   when the file name is a plan document (`plan.md`, `detailed-plan.md`,
    ///   `plan-2.md`, `my_plan.md`) or the path has a `plans` directory
    ///   component. Code files (`Sources/Plan.swift`), `README.md` and
    ///   look-alikes (`planet.md`, `planning.md`) are NOT plan files.
    /// - Dependencies: `PlanWorkspacePath.isVirtual`.
    package static func isPlanFile(_ path: String) -> Bool {
        if PlanWorkspacePath.isVirtual(path) { return true }
        let standardized = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
            .standardizingPath
            .lowercased()
        let components = standardized.split(separator: "/").map(String.init)
        if components.contains("plans") { return true }
        guard let last = components.last, last.hasSuffix(".md") else { return false }
        let stem = String(last.dropLast(3))
        // `plan` as a whole token of the stem: plan, detailed-plan, plan-2,
        // my_plan — but not planet/planning/plan2.
        return stem.components(separatedBy: CharacterSet(charactersIn: "-_"))
            .contains("plan")
    }
}
