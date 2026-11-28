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

    /// Модули без дублей ID (первое вхождение). Дубли — ошибка плана
    /// (`DUPLICATE_ID` в валидаторе), но построение словарей не должно падать.
    var uniqueModules: [CEOModule] {
        var seen = Set<String>()
        return modules.filter { seen.insert($0.id).inserted }
    }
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

struct CEOPlanIssue: Codable, Equatable {
    let code: String
    let moduleID: String
    let detail: String
}

enum CEOModePhase: String, Codable {
    case idle
    case awaitingApproval
    case running
    case paused
    case done
    case blocked
}

/// Полное состояние автономного CEO-режима; сериализуется для REST и диска.
struct CEOModeSnapshot: Codable {
    var task: String = ""
    var projectPath: String = ""
    var specText: String = ""
    var plan: CEOPlan = CEOPlan(spec: "", modules: [])
    var issues: [CEOPlanIssue] = []
    var statuses: [String: CEOModuleStatus] = [:]
    var evidence: [String: CEOEvidence] = [:]
    var critiques: [String: [String]] = [:]
    var chats: [String: String] = [:]
    var attempts: [String: Int] = [:]
    var currentModuleID: String?
    var phase: CEOModePhase = .idle
    /// Последняя ошибка прогона (таймаут чата, рестарт). Optional: старые
    /// сохранённые JSON без этого ключа декодируются как nil.
    var lastError: String?
}

struct CEOGoal: Codable, Equatable {
    let id: String
    let title: String
    let moduleID: String?
}

struct CEOAuditItem: Codable, Equatable {
    let id: String
    let expected: String
    let actual: String
    let score: Double
}
