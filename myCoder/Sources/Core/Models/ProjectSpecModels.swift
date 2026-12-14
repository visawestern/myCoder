import Foundation

package struct ProjectSpecSettings: Equatable {
    package let projectID: String
    package var plannerProviderID: String?
    package var plannerModelID: String?
    package var coderProviderID: String?
    package var coderModelID: String?
    package var status: String
    package var currentStep: String
    package var briefGoal: String?
    package var briefStack: String?
    package var briefConstraints: String?
    package var createdAt: Int64
    package var updatedAt: Int64
    package var completedAt: Int64?
    package init(projectID: String, plannerProviderID: String? = nil, plannerModelID: String? = nil, coderProviderID: String? = nil, coderModelID: String? = nil, status: String, currentStep: String, briefGoal: String? = nil, briefStack: String? = nil, briefConstraints: String? = nil, createdAt: Int64, updatedAt: Int64, completedAt: Int64? = nil) {
        self.projectID = projectID
        self.plannerProviderID = plannerProviderID
        self.plannerModelID = plannerModelID
        self.coderProviderID = coderProviderID
        self.coderModelID = coderModelID
        self.status = status
        self.currentStep = currentStep
        self.briefGoal = briefGoal
        self.briefStack = briefStack
        self.briefConstraints = briefConstraints
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
    }
}

package struct ProjectSpecChecklistItem: Equatable {
    package let id: String
    package let projectID: String
    package let itemKey: String
    package let title: String
    package var state: String
    package var detail: String?
    package let sortOrder: Int64
    package var updatedAt: Int64
    package init(id: String, projectID: String, itemKey: String, title: String, state: String, detail: String? = nil, sortOrder: Int64, updatedAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.itemKey = itemKey
        self.title = title
        self.state = state
        self.detail = detail
        self.sortOrder = sortOrder
        self.updatedAt = updatedAt
    }
}

package struct ProjectSpecTurn: Equatable {
    package let id: String
    package let projectID: String
    package let role: String
    package let content: String
    package let suggestedAnswersJSON: String?
    package let sequence: Int64
    package let createdAt: Int64
    package init(id: String, projectID: String, role: String, content: String, suggestedAnswersJSON: String? = nil, sequence: Int64, createdAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.role = role
        self.content = content
        self.suggestedAnswersJSON = suggestedAnswersJSON
        self.sequence = sequence
        self.createdAt = createdAt
    }
}

package struct ProjectSpecRevision: Equatable {
    package let id: String
    package let projectID: String
    package let version: Int64
    package let contentMarkdown: String
    package let summary: String?
    package let source: String
    package let parentRevisionID: String?
    package let createdAt: Int64
    package init(id: String, projectID: String, version: Int64, contentMarkdown: String, summary: String? = nil, source: String, parentRevisionID: String? = nil, createdAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.version = version
        self.contentMarkdown = contentMarkdown
        self.summary = summary
        self.source = source
        self.parentRevisionID = parentRevisionID
        self.createdAt = createdAt
    }
}

package struct ProjectSpecRequirement: Equatable {
    package let id: String
    package let projectID: String
    package let revisionID: String
    package let externalKey: String
    package let title: String
    package let description: String
    package let priority: String
    package var status: String
    package let acceptanceCriteriaJSON: String?
    package let createdAt: Int64
    package var updatedAt: Int64
    package init(id: String, projectID: String, revisionID: String, externalKey: String, title: String, description: String, priority: String, status: String, acceptanceCriteriaJSON: String? = nil, createdAt: Int64, updatedAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.revisionID = revisionID
        self.externalKey = externalKey
        self.title = title
        self.description = description
        self.priority = priority
        self.status = status
        self.acceptanceCriteriaJSON = acceptanceCriteriaJSON
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

package struct ProjectSpecNode: Equatable {
    package let id: String
    package let projectID: String
    package let revisionID: String
    package let externalKey: String
    package let title: String
    package let description: String
    package let kind: String
    package var status: String
    package let sortOrder: Int64
    package let acceptanceCriteriaJSON: String?
    package let createdAt: Int64
    package var updatedAt: Int64
    package init(id: String, projectID: String, revisionID: String, externalKey: String, title: String, description: String, kind: String, status: String, sortOrder: Int64, acceptanceCriteriaJSON: String? = nil, createdAt: Int64, updatedAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.revisionID = revisionID
        self.externalKey = externalKey
        self.title = title
        self.description = description
        self.kind = kind
        self.status = status
        self.sortOrder = sortOrder
        self.acceptanceCriteriaJSON = acceptanceCriteriaJSON
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

package struct ProjectSpecEdge: Equatable {
    package let id: String
    package let projectID: String
    package let fromNodeID: String
    package let toNodeID: String
    package let kind: String
    package let createdAt: Int64
    package init(id: String, projectID: String, fromNodeID: String, toNodeID: String, kind: String, createdAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.fromNodeID = fromNodeID
        self.toNodeID = toNodeID
        self.kind = kind
        self.createdAt = createdAt
    }
}

package struct ProjectSpecHistoryEntry: Equatable {
    package let id: String
    package let projectID: String
    package let entityType: String
    package let entityID: String
    package let action: String
    package let payloadJSON: String?
    package let actor: String
    package let createdAt: Int64
    package init(id: String, projectID: String, entityType: String, entityID: String, action: String, payloadJSON: String? = nil, actor: String, createdAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.entityType = entityType
        self.entityID = entityID
        self.action = action
        self.payloadJSON = payloadJSON
        self.actor = actor
        self.createdAt = createdAt
    }
}

package struct ProjectSpecNodeSession: Equatable {
    package let id: String
    package let projectID: String
    package let nodeID: String
    package let sessionID: String
    package var state: String
    package let createdAt: Int64
    package var updatedAt: Int64
    package init(id: String, projectID: String, nodeID: String, sessionID: String, state: String, createdAt: Int64, updatedAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.nodeID = nodeID
        self.sessionID = sessionID
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

package enum ProjectSpecStoreError: Error, Equatable, LocalizedError {
    case unknownNode(String)

    package var errorDescription: String? {
        switch self {
        case .unknownNode(let id):
            return "Decomposition edge references unknown node \(id)"
        }
    }
}
