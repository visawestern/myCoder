import Foundation

/// Future host-adapter input and matching policy only. A successful match is
/// NOT permission to dispatch. Nothing here registers a host, parses human
/// intent, trusts tool text, reads credentials, performs SSH, persists a grant
/// or consumes a grant atomically. Do not expose these host values to a model.
package enum ProjectRemoteGrantPolicy {
    package enum Operation: Equatable, Sendable {
        /// A finite read-only comparison of the registered project root.
        case compareProjectSnapshot
        /// A host-defined versioned deployment template and exact artifact.
        case deploy(templateID: UUID, templateRevision: UInt64, artifactSHA256: Data)

        var isValid: Bool {
            switch self {
            case .compareProjectSnapshot: return true
            case let .deploy(_, revision, digest): return revision > 0 && digest.count == 32
            }
        }
    }

    /// Captured by host admission from the original persisted human row and
    /// current registered parent project/attempt; never reconstructed from
    /// model text, display selection or a child. Raw prompt is not retained.
    package struct Owner: Equatable, Sendable {
        package let project: ProjectRemoteTarget.Project
        package let sessionID: Data
        package let humanID: Data
        package let humanRowID: Int64
        package let humanCreatedAtSeconds: Int64
        package let rawPromptSHA256: Data
        package let attemptID: UUID
        package let storageGeneration: UUID
        package let schemaVersion: Int64
        package let projectEpoch: UUID
        package let chatEpoch: UInt64

        package init?(project: ProjectRemoteTarget.Project, sessionID: String, humanID: String,
                      humanRowID: Int64, humanCreatedAtSeconds: Int64, rawPromptSHA256: Data,
                      attemptID: UUID, storageGeneration: UUID, schemaVersion: Int64,
                      projectEpoch: UUID, chatEpoch: UInt64) {
            guard RemoteTargetShape.validIdentity(sessionID), RemoteTargetShape.validIdentity(humanID),
                  humanRowID > 0, humanCreatedAtSeconds > 0, rawPromptSHA256.count == 32,
                  schemaVersion >= 0 else { return nil }
            self.project = project
            self.sessionID = Data(sessionID.utf8)
            self.humanID = Data(humanID.utf8)
            self.humanRowID = humanRowID
            self.humanCreatedAtSeconds = humanCreatedAtSeconds
            self.rawPromptSHA256 = rawPromptSHA256
            self.attemptID = attemptID
            self.storageGeneration = storageGeneration
            self.schemaVersion = schemaVersion
            self.projectEpoch = projectEpoch
            self.chatEpoch = chatEpoch
        }
    }

    /// This observation must come from the future owner-managed local registry,
    /// not a newly discovered peer, a project file, or a tool result.
    package enum RegistryObservation: Equatable, Sendable {
        case ownerVerified(target: ProjectRemoteTarget, hostKeySHA256: Data)
        case unavailable
        case revoked

        var verifiedTarget: ProjectRemoteTarget? {
            guard case let .ownerVerified(target, digest) = self,
                  digest.count == 32, digest == target.hostKeySHA256 else { return nil }
            return target
        }
    }

    /// A future host adapter must establish this provenance itself; these
    /// values intentionally have no decoding or model-facing parsing route.
    package enum SelectionOrigin: Equatable, Sendable {
        case authenticatedOriginalHumanSelection
        case queuedOrRetried
        case automaticOrChild
        case modelOrToolOutput
    }

    package struct Selection: Equatable, Sendable {
        package let id: UUID
        package let owner: Owner
        package let target: ProjectRemoteTarget
        package let operation: Operation
        package let origin: SelectionOrigin

        package init(id: UUID, owner: Owner, target: ProjectRemoteTarget,
                      operation: Operation, origin: SelectionOrigin) {
            self.id = id
            self.owner = owner
            self.target = target
            self.operation = operation
            self.origin = origin
        }
    }

    /// The ephemeral candidate binds exactly one original live attempt to
    /// one target revision and operation. Times are monotonic ticks in the
    /// same process and time base supplied by the eventual host.
    package struct Candidate: Equatable, Sendable {
        package let id: UUID
        package let owner: Owner
        package let target: ProjectRemoteTarget
        package let operation: Operation
        package let issuedAt: UInt64
        package let expiresAt: UInt64

        fileprivate init(selection: Selection, issuedAt: UInt64, expiresAt: UInt64) {
            id = selection.id
            owner = selection.owner
            target = selection.target
            operation = selection.operation
            self.issuedAt = issuedAt
            self.expiresAt = expiresAt
        }
    }

    /// Future host must retain and atomically consume the exact ID; an
    /// ordinary model request cannot choose this state or reset it.
    package enum Lifecycle: Equatable, Sendable {
        case available(id: UUID)
        case consumed
        case revoked
    }

    /// Proposed finite operation only; no host, password, command or flags
    /// can be supplied alongside this request.
    package struct Request: Equatable, Sendable {
        package let targetID: UUID
        package let revision: UInt64
        package let operation: Operation

        package init(targetID: UUID, revision: UInt64, operation: Operation) {
            self.targetID = targetID
            self.revision = revision
            self.operation = operation
        }
    }

    package enum Denial: Equatable, Sendable {
        case cancelled
        case originalHumanRequired
        case ownerChanged
        case targetUnavailableOrUnverified
        case targetChanged
        case invalidOperation
        case operationChanged
        case invalidLifetime
        case expiredOrClockChanged
        case unavailableCandidate
        case peerKeyUnknownOrChanged
    }

    package enum Proposal: Equatable, Sendable {
        case candidate(Candidate)
        case denied(Denial)
    }

    package enum Match: Equatable, Sendable {
        /// Matching structural facts only. Host atomic consumption and live
        /// adapter gates still apply. This cannot authorize any SSH action.
        case matchingFacts
        case denied(Denial)
    }

    /// - Input: typed original human selection, live owner and owner-verified target.
    /// - Output: one ephemeral candidate or explicit denial.
    /// - What: bind exact facts without inferring intent or conferring authority.
    /// - Dependencies: fresh host observations, monotonic lifetime and exact value equality.
    package static func propose(selection: Selection, currentOwner: Owner?,
                                registry: RegistryObservation, now: UInt64,
                                expiresAt: UInt64, isCancelled: Bool) -> Proposal {
        guard !isCancelled else { return .denied(.cancelled) }
        guard selection.origin == .authenticatedOriginalHumanSelection else {
            return .denied(.originalHumanRequired)
        }
        guard currentOwner == selection.owner, selection.owner.project == selection.target.project else {
            return .denied(.ownerChanged)
        }
        guard let target = registry.verifiedTarget else { return .denied(.targetUnavailableOrUnverified) }
        guard target == selection.target else { return .denied(.targetChanged) }
        guard selection.operation.isValid else { return .denied(.invalidOperation) }
        guard now < expiresAt else { return .denied(.invalidLifetime) }
        return .candidate(.init(selection: selection, issuedAt: now, expiresAt: expiresAt))
    }

    /// - Input: retained candidate plus fresh owner, registry, physical peer key and one-use lifecycle.
    /// - Output: exact matching facts, or an explicit reason to withhold dispatch.
    /// - What: recheck the same attempt, target and finite operation; reject expiry/replay/pin changes.
    /// - Dependencies: verified host adapter, same-process monotonic clock, and atomic host lifecycle outside Core.
    package static func match(candidate: Candidate, currentOwner: Owner?, registry: RegistryObservation,
                              request: Request, lifecycle: Lifecycle, observedPeerHostKeySHA256: Data?,
                              now: UInt64, isCancelled: Bool) -> Match {
        guard !isCancelled else { return .denied(.cancelled) }
        guard candidate.issuedAt <= now, now < candidate.expiresAt else {
            return .denied(.expiredOrClockChanged)
        }
        guard lifecycle == .available(id: candidate.id) else { return .denied(.unavailableCandidate) }
        guard currentOwner == candidate.owner else { return .denied(.ownerChanged) }
        guard let target = registry.verifiedTarget else { return .denied(.targetUnavailableOrUnverified) }
        guard target == candidate.target, request.targetID == candidate.target.id,
              request.revision == candidate.target.revision else { return .denied(.targetChanged) }
        guard request.operation.isValid else { return .denied(.invalidOperation) }
        guard request.operation == candidate.operation else { return .denied(.operationChanged) }
        guard let observedPeerHostKeySHA256, observedPeerHostKeySHA256.count == 32,
              observedPeerHostKeySHA256 == target.hostKeySHA256 else { return .denied(.peerKeyUnknownOrChanged) }
        return .matchingFacts
    }
}
