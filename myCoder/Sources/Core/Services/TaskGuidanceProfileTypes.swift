import Foundation

/// Recommendation-only profile vocabulary. It does not authorize a tool, load
/// a skill body, mutate an existing system prompt or select an active route.
package enum TaskGuidanceProfile: String, CaseIterable, Equatable, Sendable {
    case conversation
    case brainstorm
    case research
    case deepResearch = "deep-research"
    case projectArchitecture = "project-architecture"
    case atomicTaskPlanning = "atomic-task-planning"
    case implementation
    case repair
    case testing
    case codeReview = "code-review"

    package var versionedID: String { "host-guidance/" + rawValue + "@1" }

    package var isExecutionOriented: Bool {
        self == .implementation || self == .repair || self == .testing
    }
}

/// Bounded metadata-search suggestion; its strings are not model instructions.
/// The Storage caller still owns exact current generation, catalog, stack and
/// approval admission before any reading. No body or runtime authority here.
package struct TaskGuidanceCatalogHint: Equatable, Sendable {
    package let queryText: String
    package let verifiedStack: String?
}
