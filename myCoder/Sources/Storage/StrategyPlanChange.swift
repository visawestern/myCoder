import Foundation

package enum StrategyPlanError: Error, Equatable {
    case stale, invalidGraph, unverified, notConfirmed
}

/// Bounded, typed review input. Never parsed from external report text.
package struct StrategyPlanStep: Codable, Sendable {
    package let key: String
    package let title: String
    package let detail: String
    package let acceptance: [String]
    package let dependsOn: [String]

    package init(key: String, title: String, detail: String, acceptance: [String], dependsOn: [String]) {
        self.key = key
        self.title = title
        self.detail = detail
        self.acceptance = acceptance
        self.dependsOn = dependsOn
    }
}

package struct StrategyPlanPrerequisite: Codable, Sendable {
    package let pendingTask: String
    package let newRequirement: String

    package init(pendingTask: String, newRequirement: String) {
        self.pendingTask = pendingTask
        self.newRequirement = newRequirement
    }
}

package struct StrategyPlanChange: Codable, Sendable {
    package let additions: [StrategyPlanStep]
    package let prerequisites: [StrategyPlanPrerequisite]

    package init(additions: [StrategyPlanStep], prerequisites: [StrategyPlanPrerequisite] = []) {
        self.additions = additions
        self.prerequisites = prerequisites
    }
}

