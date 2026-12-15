import Foundation

import MyCoderCore
import MyCoderStorage
/// Автономный модуль техзадания. Модель намеренно «плоская» и переносимая:
/// никаких ссылок на AppState, модели или UI.
package struct CEOModule: Codable, Equatable, Identifiable {
    package let id: String
    package let title: String
    package var parentID: String?
    package var childIDs: [String]
    package var sourceReference: String?
    package var requiresSource: Bool
    package var requirements: [String]
    package var acceptanceCriteria: [String]
    package var standaloneTest: String
    package var brief: String

    package init(id: String, title: String, parentID: String? = nil, childIDs: [String] = [],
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
package struct CEOPlan: Codable, Equatable {
    package var spec: String
    package var modules: [CEOModule]

    /// Модули без дублей ID (первое вхождение). Дубли — ошибка плана
    /// (`DUPLICATE_ID` в валидаторе), но построение словарей не должно падать.
    package var uniqueModules: [CEOModule] {
        var seen = Set<String>()
        return modules.filter { seen.insert($0.id).inserted }
    }
}

/// Бинарные доказательства по модулю: без них критика не считается пустой.
package struct CEOEvidence: Codable, Equatable {
    package var testResult: String
    package var criteria: [String: Bool]
    package var hasReferenceComparison: Bool
    package var deviations: [String]

    package init(testResult: String, criteria: [String: Bool], hasReferenceComparison: Bool, deviations: [String]) {
        self.testResult = testResult
        self.criteria = criteria
        self.hasReferenceComparison = hasReferenceComparison
        self.deviations = deviations
    }
}

package enum CEOModuleStatus: String, Codable {
    case pending
    case inProgress
    case accepted
    case blocked
}

package struct CEOPlanIssue: Codable, Equatable {
    package let code: String
    package let moduleID: String
    package let detail: String

    package init(code: String, moduleID: String, detail: String) {
        self.code = code
        self.moduleID = moduleID
        self.detail = detail
    }
}

package enum CEOModePhase: String, Codable {
    case idle
    case awaitingApproval
    case running
    case paused
    case done
    case blocked
}

/// Полное состояние автономного CEO-режима; сериализуется для REST и диска.
package struct CEOModeSnapshot: Codable {
    package var task: String = ""
    package var projectPath: String = ""
    package var specText: String = ""
    package var plan: CEOPlan = CEOPlan(spec: "", modules: [])
    package var issues: [CEOPlanIssue] = []
    package var statuses: [String: CEOModuleStatus] = [:]
    package var evidence: [String: CEOEvidence] = [:]
    package var critiques: [String: [String]] = [:]
    package var chats: [String: String] = [:]
    package var attempts: [String: Int] = [:]
    package var currentModuleID: String?
    package var phase: CEOModePhase = .idle
    /// Последняя ошибка прогона (таймаут чата, рестарт). Optional: старые
    /// сохранённые JSON без этого ключа декодируются как nil.
    package var lastError: String?

    package init(task: String = "", projectPath: String = "", specText: String = "", plan: CEOPlan = CEOPlan(spec: "", modules: []), issues: [CEOPlanIssue] = [], statuses: [String: CEOModuleStatus] = [:], evidence: [String: CEOEvidence] = [:], critiques: [String: [String]] = [:], chats: [String: String] = [:], attempts: [String: Int] = [:], currentModuleID: String? = nil, phase: CEOModePhase = .idle, lastError: String? = nil) {
        self.task = task
        self.projectPath = projectPath
        self.specText = specText
        self.plan = plan
        self.issues = issues
        self.statuses = statuses
        self.evidence = evidence
        self.critiques = critiques
        self.chats = chats
        self.attempts = attempts
        self.currentModuleID = currentModuleID
        self.phase = phase
        self.lastError = lastError
    }
}

package struct CEOGoal: Codable, Equatable {
    package let id: String
    package let title: String
    package let moduleID: String?

    package init(id: String, title: String, moduleID: String? = nil) {
        self.id = id
        self.title = title
        self.moduleID = moduleID
    }
}

package struct CEOAuditItem: Codable, Equatable {
    package let id: String
    package let expected: String
    package let actual: String
    package let score: Double

    package init(id: String, expected: String, actual: String, score: Double) {
        self.id = id
        self.expected = expected
        self.actual = actual
        self.score = score
    }
}
