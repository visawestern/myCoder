import Foundation
import Testing
import MyCoderCore

@Suite("Inactive exact project remote-target matching")
struct ProjectRemoteGrantPolicyTests {
    private typealias Policy = ProjectRemoteGrantPolicy
    private typealias Target = ProjectRemoteTarget
    private typealias Owner = Policy.Owner
    private typealias Operation = Policy.Operation

    private let pin = Data(repeating: 17, count: 32)
    private let changedPin = Data(repeating: 18, count: 32)
    private let promptDigest = Data(repeating: 19, count: 32)
    private let artifactDigest = Data(repeating: 20, count: 32)

    private struct Fixture {
        let owner: Owner
        let target: Target
        let selection: Policy.Selection
        let candidate: Policy.Candidate

        var registry: Policy.RegistryObservation {
            .ownerVerified(target: target, hostKeySHA256: target.hostKeySHA256)
        }

        var request: Policy.Request {
            .init(targetID: target.id, revision: target.revision, operation: selection.operation)
        }
    }

    private enum FixtureError: Error {
        case missingCandidate
    }

    private func makeFixture(operation: Operation = .compareProjectSnapshot) throws -> Fixture {
        let project = try #require(Target.Project(stableID: "registered-incarnation", registeredRoot: "/workspace/café"))
        let owner = try #require(Owner(project: project, sessionID: "chat-é", humanID: "human-é",
            humanRowID: 5, humanCreatedAtSeconds: 100, rawPromptSHA256: promptDigest,
            attemptID: UUID(), storageGeneration: UUID(), schemaVersion: 9, projectEpoch: UUID(), chatEpoch: 12))
        let endpoint = try #require(Target.Endpoint(host: "deploy.example", login: "release", port: 22))
        let target = try #require(Target(id: UUID(), revision: 3, project: project,
            endpoint: endpoint, remoteRoot: "/srv/café", hostKeySHA256: pin))
        let selection = Policy.Selection(id: UUID(), owner: owner, target: target,
            operation: operation, origin: .authenticatedOriginalHumanSelection)
        let result = Policy.propose(selection: selection, currentOwner: owner,
            registry: .ownerVerified(target: target, hostKeySHA256: pin), now: 10,
            expiresAt: 100, isCancelled: false)
        guard case let .candidate(candidate) = result else { throw FixtureError.missingCandidate }
        return .init(owner: owner, target: target, selection: selection, candidate: candidate)
    }

    private func propose(_ f: Fixture, selection: Policy.Selection? = nil,
                         owner: Owner? = nil, registry: Policy.RegistryObservation? = nil,
                         now: UInt64 = 10, expires: UInt64 = 100, cancelled: Bool = false) -> Policy.Proposal {
        Policy.propose(selection: selection ?? f.selection, currentOwner: owner ?? f.owner,
                       registry: registry ?? f.registry, now: now, expiresAt: expires, isCancelled: cancelled)
    }

    private func match(_ f: Fixture, owner: Owner? = nil, registry: Policy.RegistryObservation? = nil,
                       request: Policy.Request? = nil, lifecycle: Policy.Lifecycle? = nil,
                       peer: Data? = nil, now: UInt64 = 11, cancelled: Bool = false) -> Policy.Match {
        Policy.match(candidate: f.candidate, currentOwner: owner ?? f.owner, registry: registry ?? f.registry,
            request: request ?? f.request, lifecycle: lifecycle ?? .available(id: f.candidate.id),
            observedPeerHostKeySHA256: peer ?? f.target.hostKeySHA256, now: now, isCancelled: cancelled)
    }

    private func ownerVariant(_ original: Owner, project: Target.Project? = nil, session: String = "chat-é",
                              human: String = "human-é", row: Int64? = nil, created: Int64? = nil,
                              digest: Data? = nil, attempt: UUID? = nil, generation: UUID? = nil,
                              schema: Int64? = nil, epoch: UUID? = nil, chatEpoch: UInt64? = nil) throws -> Owner {
        try #require(Owner(project: project ?? original.project, sessionID: session, humanID: human,
            humanRowID: row ?? original.humanRowID, humanCreatedAtSeconds: created ?? original.humanCreatedAtSeconds,
            rawPromptSHA256: digest ?? original.rawPromptSHA256, attemptID: attempt ?? original.attemptID,
            storageGeneration: generation ?? original.storageGeneration, schemaVersion: schema ?? original.schemaVersion,
            projectEpoch: epoch ?? original.projectEpoch, chatEpoch: chatEpoch ?? original.chatEpoch))
    }

    private func targetVariant(_ original: Target, id: UUID? = nil, revision: UInt64? = nil,
                               project: Target.Project? = nil, endpoint: Target.Endpoint? = nil,
                               root: String = "/srv/café", digest: Data? = nil) throws -> Target {
        try #require(Target(id: id ?? original.id, revision: revision ?? original.revision,
            project: project ?? original.project, endpoint: endpoint ?? original.endpoint,
            remoteRoot: root, hostKeySHA256: digest ?? original.hostKeySHA256))
    }

    @Test("Endpoint forms are explicit ASCII names or IPs, never CLI or SSH-config aliases")
    func endpointShape() {
        for host in ["deploy.example", "node-2.internal.example", "192.0.2.1", "2001:db8::1", "::1", "::",
                     "1:2:3:4:5:6:7:8"] {
            #expect(Target.Endpoint(host: host, login: "release_User-2", port: 65_535) != nil)
        }
        for host in ["", "server", "Deploy.example", "example.org.", "https://deploy.example", "u@deploy.example",
                     "-o.example", "a..example", "deploy.example/path", "deploy.example\n", "dép.example",
                     "127.1", "01.2.3.4", "256.2.3.4", "0x7f.0x0.0x0.0x1", "2130706433", "a.123",
                     "[2001:db8::1]", "fe80::1%en0", "2001:0db8::1", "2001:::1", "1:2:3:4:5:6:7::8",
                     String(repeating: "x", count: 64) + ".example"] {
            #expect(Target.Endpoint(host: host, login: "release", port: 22) == nil)
        }
        for login in ["", "-o", "user@host", "user/path", "user name", "user\u{0}", "usér"] {
            #expect(Target.Endpoint(host: "deploy.example", login: login, port: 22) == nil)
        }
        for port in [Int.min, -1, 0, 65_536, Int.max] {
            #expect(Target.Endpoint(host: "deploy.example", login: "release", port: port) == nil)
        }
    }

    @Test("Target roots, opaque identities, revisions and digest shapes reject malformed values")
    func targetShape() throws {
        let f = try makeFixture()
        for root in ["", "/", "relative", "/srv/", "/srv//x", "/srv/./app", "/srv/../app", "/srv/a\n",
                     "/srv/\u{0}", "/srv//\u{301}x", "/srv/./\u{301}x", "/" + String(repeating: "x", count: 4_096)] {
            #expect(Target.Project(stableID: "p", registeredRoot: root) == nil)
            #expect(Target(id: UUID(), revision: 1, project: f.target.project, endpoint: f.target.endpoint,
                remoteRoot: root, hostKeySHA256: pin) == nil)
        }
        for value in ["", "bad\u{0}id", "bad\nid", String(repeating: "x", count: 1_025)] {
            #expect(Target.Project(stableID: value, registeredRoot: "/p") == nil)
        }
        #expect(Target(id: UUID(), revision: 0, project: f.target.project, endpoint: f.target.endpoint,
            remoteRoot: "/srv/app", hostKeySHA256: pin) == nil)
        for count in [0, 31, 33] {
            #expect(Target(id: UUID(), revision: 1, project: f.target.project, endpoint: f.target.endpoint,
                remoteRoot: "/srv/app", hostKeySHA256: Data(repeating: 0, count: count)) == nil)
        }
    }

    @Test("A valid candidate records the selected target, exact human attempt and monotonic lifetime")
    func candidateFacts() throws {
        let f = try makeFixture()
        #expect(f.candidate.id == f.selection.id)
        #expect(f.candidate.owner == f.owner && f.candidate.target == f.target)
        #expect(f.candidate.operation == .compareProjectSnapshot)
        #expect(f.candidate.issuedAt == 10 && f.candidate.expiresAt == 100)
        #expect(match(f) == .matchingFacts)
    }

    @Test("Only the original authenticated selection with current owner and verified pin can propose")
    func originalHumanOnly() throws {
        let f = try makeFixture()
        for origin: Policy.SelectionOrigin in [.queuedOrRetried, .automaticOrChild, .modelOrToolOutput] {
            let selection = Policy.Selection(id: UUID(), owner: f.owner, target: f.target,
                operation: .compareProjectSnapshot, origin: origin)
            #expect(propose(f, selection: selection) == .denied(.originalHumanRequired))
        }
        #expect(Policy.propose(selection: f.selection, currentOwner: nil, registry: f.registry,
            now: 10, expiresAt: 100, isCancelled: false) == .denied(.ownerChanged))
        let otherProject = try #require(Target.Project(stableID: "another", registeredRoot: "/workspace/café"))
        let otherOwner = try ownerVariant(f.owner, project: otherProject)
        let selection = Policy.Selection(id: UUID(), owner: otherOwner, target: f.target,
            operation: .compareProjectSnapshot, origin: .authenticatedOriginalHumanSelection)
        #expect(propose(f, selection: selection, owner: otherOwner) == .denied(.ownerChanged))
        #expect(propose(f, registry: .unavailable) == .denied(.targetUnavailableOrUnverified))
        #expect(propose(f, registry: .revoked) == .denied(.targetUnavailableOrUnverified))
        #expect(propose(f, registry: .ownerVerified(target: f.target, hostKeySHA256: changedPin))
            == .denied(.targetUnavailableOrUnverified))
        #expect(propose(f, registry: .ownerVerified(target: f.target, hostKeySHA256: Data()))
            == .denied(.targetUnavailableOrUnverified))
        let changedTarget = try targetVariant(f.target, revision: 4)
        #expect(propose(f, registry: .ownerVerified(target: changedTarget, hostKeySHA256: pin))
            == .denied(.targetChanged))
    }

    @Test("Owner initializers reject invalid row, prompt digest, identifier and storage schema")
    func malformedOwner() throws {
        let f = try makeFixture()
        let constructor: (String, String, Int64, Int64, Data, Int64) -> Owner? = {
            Owner(project: f.owner.project, sessionID: $0, humanID: $1,
                humanRowID: $2, humanCreatedAtSeconds: $3, rawPromptSHA256: $4,
                attemptID: UUID(), storageGeneration: UUID(), schemaVersion: $5,
                projectEpoch: UUID(), chatEpoch: 0)
        }
        #expect(constructor("chat", "human", 1, 1, promptDigest, 0) != nil)
        #expect(constructor("", "human", 1, 1, promptDigest, 0) == nil)
        #expect(constructor("chat", "human\u{0}", 1, 1, promptDigest, 0) == nil)
        #expect(constructor("chat", "human", 0, 1, promptDigest, 0) == nil)
        #expect(constructor("chat", "human", 1, 0, promptDigest, 0) == nil)
        #expect(constructor("chat", "human", 1, 1, Data(), 0) == nil)
        #expect(constructor("chat", "human", 1, 1, promptDigest, -1) == nil)
    }

    @Test("Each changed owner fact, including Unicode-equivalent bytes and recreated rows, refuses")
    func ownerChanged() throws {
        let f = try makeFixture()
        let otherProject = try #require(Target.Project(stableID: "recreated", registeredRoot: "/workspace/café"))
        let aliasRoot = try #require(Target.Project(stableID: "registered-incarnation",
                                                    registeredRoot: "/workspace/cafe\u{301}"))
        let variants = try [
            ownerVariant(f.owner, project: otherProject), ownerVariant(f.owner, project: aliasRoot),
            ownerVariant(f.owner, session: "chat-e\u{301}"), ownerVariant(f.owner, human: "human-e\u{301}"),
            ownerVariant(f.owner, row: 6), ownerVariant(f.owner, created: 101),
            ownerVariant(f.owner, digest: changedPin), ownerVariant(f.owner, attempt: UUID()),
            ownerVariant(f.owner, generation: UUID()), ownerVariant(f.owner, schema: 10),
            ownerVariant(f.owner, epoch: UUID()), ownerVariant(f.owner, chatEpoch: 13)
        ]
        for owner in variants {
            #expect(match(f, owner: owner) == .denied(.ownerChanged))
        }
        #expect(Policy.match(candidate: f.candidate, currentOwner: nil, registry: f.registry, request: f.request,
            lifecycle: .available(id: f.candidate.id), observedPeerHostKeySHA256: pin, now: 11,
            isCancelled: false) == .denied(.ownerChanged))
    }

    @Test("Any destination, account, root, port, key or registry revision change invalidates the candidate")
    func targetChanged() throws {
        let f = try makeFixture()
        let otherHost = try #require(Target.Endpoint(host: "other.example", login: "release", port: 22))
        let otherLogin = try #require(Target.Endpoint(host: "deploy.example", login: "Release", port: 22))
        let otherPort = try #require(Target.Endpoint(host: "deploy.example", login: "release", port: 2222))
        let variants = try [
            targetVariant(f.target, id: UUID()), targetVariant(f.target, revision: 4),
            targetVariant(f.target, endpoint: otherHost), targetVariant(f.target, endpoint: otherLogin),
            targetVariant(f.target, endpoint: otherPort), targetVariant(f.target, root: "/srv/cafe\u{301}"),
            targetVariant(f.target, root: "/srv/other"), targetVariant(f.target, digest: changedPin)
        ]
        for target in variants {
            #expect(match(f, registry: .ownerVerified(target: target, hostKeySHA256: target.hostKeySHA256))
                == .denied(.targetChanged))
        }
        #expect(match(f, registry: .unavailable) == .denied(.targetUnavailableOrUnverified))
        #expect(match(f, registry: .revoked) == .denied(.targetUnavailableOrUnverified))
        #expect(match(f, registry: .ownerVerified(target: f.target, hostKeySHA256: changedPin))
            == .denied(.targetUnavailableOrUnverified))
        for request in [
            Policy.Request(targetID: UUID(), revision: f.target.revision, operation: .compareProjectSnapshot),
            Policy.Request(targetID: f.target.id, revision: 0, operation: .compareProjectSnapshot),
            Policy.Request(targetID: f.target.id, revision: 2, operation: .compareProjectSnapshot)
        ] {
            #expect(match(f, request: request) == .denied(.targetChanged))
        }
    }

    @Test("Comparison cannot widen into deployment, and deployment binds template and artifact exactly")
    func exactOperation() throws {
        let template = UUID()
        let deployment = Operation.deploy(templateID: template, templateRevision: 2, artifactSHA256: artifactDigest)
        let compare = try makeFixture()
        let deploy = try makeFixture(operation: deployment)
        #expect(match(deploy) == .matchingFacts)
        #expect(match(compare, request: .init(targetID: compare.target.id, revision: compare.target.revision,
            operation: deployment)) == .denied(.operationChanged))
        for operation in [
            Operation.compareProjectSnapshot,
            .deploy(templateID: UUID(), templateRevision: 2, artifactSHA256: artifactDigest),
            .deploy(templateID: template, templateRevision: 3, artifactSHA256: artifactDigest),
            .deploy(templateID: template, templateRevision: 2, artifactSHA256: changedPin)
        ] {
            #expect(match(deploy, request: .init(targetID: deploy.target.id, revision: deploy.target.revision,
                operation: operation)) == .denied(.operationChanged))
        }
        for operation in [
            Operation.deploy(templateID: template, templateRevision: 0, artifactSHA256: artifactDigest),
            .deploy(templateID: template, templateRevision: 2, artifactSHA256: Data()),
            .deploy(templateID: template, templateRevision: 2, artifactSHA256: Data(repeating: 0, count: 33))
        ] {
            let selection = Policy.Selection(id: UUID(), owner: deploy.owner, target: deploy.target,
                operation: operation, origin: .authenticatedOriginalHumanSelection)
            #expect(propose(deploy, selection: selection) == .denied(.invalidOperation))
            #expect(match(deploy, request: .init(targetID: deploy.target.id, revision: deploy.target.revision,
                operation: operation)) == .denied(.invalidOperation))
        }
    }

    @Test("Peer pin, one-use lifecycle, expiry, backward ticks and Stop each independently refuse")
    func currentEvidence() throws {
        let f = try makeFixture()
        #expect(match(f, now: 10) == .matchingFacts)
        #expect(match(f, now: 99) == .matchingFacts)
        for tick: UInt64 in [0, 9, 100, 101, UInt64.max] {
            #expect(match(f, now: tick) == .denied(.expiredOrClockChanged))
        }
        #expect(propose(f, now: 10, expires: 10) == .denied(.invalidLifetime))
        #expect(propose(f, now: UInt64.max, expires: 100) == .denied(.invalidLifetime))
        #expect(propose(f, cancelled: true) == .denied(.cancelled))
        #expect(match(f, cancelled: true) == .denied(.cancelled))
        for lifecycle: Policy.Lifecycle in [.available(id: UUID()), .revoked, .consumed] {
            #expect(match(f, lifecycle: lifecycle) == .denied(.unavailableCandidate))
        }
        for digest in [changedPin, Data(), Data(repeating: 17, count: 31)] {
            #expect(match(f, peer: digest) == .denied(.peerKeyUnknownOrChanged))
        }
        #expect(Policy.match(candidate: f.candidate, currentOwner: f.owner, registry: f.registry,
            request: f.request, lifecycle: .available(id: f.candidate.id), observedPeerHostKeySHA256: nil,
            now: 11, isCancelled: false) == .denied(.peerKeyUnknownOrChanged))
    }
}
