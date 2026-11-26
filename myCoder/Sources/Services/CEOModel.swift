import Foundation

/// Автономный модуль техзадания. Модель намеренно «плоская» и переносимая:
/// никаких ссылок на AppState, модели или UI.
struct CEOModule: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    var parentID: String?
    var childIDs: [String]
    var sourceReference: String?
    var requiresSource: Bool
    var requirements: [String]
    var acceptanceCriteria: [String]
    var standaloneTest: String
    var brief: String

    init(id: String, title: String, parentID: String? = nil, childIDs: [String] = [],
         sourceReference: String? = nil, requiresSource: Bool = false,
         requirements: [String] = [], acceptanceCriteria: [String] = [],
         standaloneTest: String = "", brief: String = "") {
        self.id = id
        self.title = title
        self.parentID = parentID
        self.childIDs = childIDs
        self.sourceReference = sourceReference
        self.requiresSource = requiresSource
        self.requirements = requirements
        self.acceptanceCriteria = acceptanceCriteria
        self.standaloneTest = standaloneTest
        self.brief = brief
    }
}

/// План: корневое ТЗ + дерево модулей (связи только вниз).
struct CEOPlan: Codable, Equatable {
    var spec: String
    var modules: [CEOModule]
}

/// Бинарные доказательства по модулю: без них критика не считается пустой.
struct CEOEvidence: Codable, Equatable {
    var testResult: String
    var criteria: [String: Bool]
    var hasReferenceComparison: Bool
    var deviations: [String]
}

enum CEOModuleStatus: String, Codable {
    case pending
    case inProgress
    case accepted
    case blocked
}

struct CEOPlanIssue: Equatable {
    let code: String
    let moduleID: String
    let detail: String
}

struct CEOGoal: Codable, Equatable {
    let id: String
    let title: String
    let moduleID: String?
}

struct CEOAuditItem: Equatable {
    let id: String
    let expected: String
    let actual: String
    let score: Double
}
