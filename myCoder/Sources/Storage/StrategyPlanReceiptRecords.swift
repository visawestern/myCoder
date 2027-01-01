import Foundation

package struct StrategyPlanAcceptanceReceipt: Equatable, Sendable {
    package let proposalID: String
    package let revisionID: String
    package let version: Int64
    package let alreadyCommitted: Bool
}

package struct StrategyPlanEvidenceReceipt: Equatable, Sendable {
    package let id: String
    package let baseRevisionID: String
    package let alreadyCommitted: Bool
}

struct StrategyEvidenceRecord: Codable {
    let baseRevisionID: String
    let baseDigest: Data
    let taskID: String
    let taskDigest: Data
    let workerID: String
    let verifierID: String
    let workerDigest: Data
    let verifierDigest: Data
}

struct StrategyProposalRecord: Codable {
    let baseRevisionID: String
    let baseVersion: Int64
    let baseDigest: Data
    let presentationOwner: StrategyPlanStoredPresentationOwner
    let taskID: String
    let taskDigest: Data
    let workerID: String
    let verifierID: String
    let workerIncarnation: Int64
    let verifierIncarnation: Int64
    let change: StrategyPlanChange
    let approvalFloor: Int64
    let verifiedCandidateDigest: String?
}

struct StrategyAcceptanceRecord: Codable {
    let proposalID: String
    let humanID: String
    let humanRow: Int64
    let authorizationKind: String?
    let revisionID: String
    let graphDigest: Data
}

