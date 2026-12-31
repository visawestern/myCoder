import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Inactive Orchestrator original-human and one-use attempt policy")
struct OrchestratorHumanIntakeTests {
    private typealias Intake = OrchestratorHumanIntake
    private typealias Receipt = TaskGuidanceOwnerReceipt

    @MainActor
    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let scope: OrdinaryStoredHistoryScope
        let registry: CapturedRoutedProjectRegistryWitness
        let route: Receipt.RouteIdentity
        let continuation: TaskGuidanceProfileSelection.ContinuationOwner
        let phases = TurnPhaseCenter()
        let modeEpoch = UUID()
        let routesEpoch = UUID()
        let projectEpoch = UUID()
        let userID = UUID().uuidString
        let assistantID = UUID().uuidString
        let logicalID = UUID().uuidString
        let reservation = UUID()
        let prompt = "Implement a Swift API e\u{0301}"

        init(serve: Bool = true) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let root = "/synthetic/orchestrator-intake-" + UUID().uuidString
            let session = "synthetic-" + UUID().uuidString
            try db.insertProject(id: root, name: "Synthetic", path: root)
            try db.insertSession(id: session, projectId: root, title: "Synthetic", directory: root)
            let generation = try #require(db.startupReadReceipt)
            let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root,
                expectedGeneration: generation)
            self.db = db
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
            self.scope = scope
            registry = try #require(try db.captureRoutedProjectRegistry(scope))
            continuation = .init(sceneID: UUID(), sceneVisit: UUID(), feedVisit: UUID(), databaseVisit: UUID(),
                sessionID: Data(session.utf8), projectRoot: Data(root.utf8), taskID: UUID())
            let sendRoute: SendRoute = serve ? .mimoServe : .openAICompatible(
                baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "synthetic-model")
            route = try #require(Receipt.RouteIdentity(route: sendRoute,
                providerID: "synthetic-provider", modelID: "synthetic-model"))
        }

        func owner(context: ContextMode = .orchestrator, mode: AgentMode = .build,
                   modeRevision: UUID? = nil, routeRevision: UUID? = nil,
                   registry replacement: CapturedRoutedProjectRegistryWitness? = nil,
                   bridge differentBridge: DatabaseBridge? = nil) throws -> Intake.OwnerState {
            let value = try #require(Receipt.Scope(owner: continuation, backendProjectEpoch: projectEpoch,
                backendChatEpoch: 1, bridge: ObjectIdentifier(differentBridge ?? bridge),
                storedOwner: scope.owner, storage: scope.storage, contextMode: context, agentMode: mode, route: route,
                stage: .init(scope: .existingChange, stage: .implementAtom, dependenciesVerified: true),
                verifiedStack: "Swift"))
            return .init(scope: value, registry: replacement ?? registry, modeEpoch: modeRevision ?? modeEpoch,
                         routesEpoch: routeRevision ?? routesEpoch)
        }

        func immediate(owner: Intake.OwnerState? = nil, prompt: String? = nil,
                       origin: Receipt.Origin = .human) throws -> Intake? {
            .init(owner: try owner ?? self.owner(), origin: origin, userID: userID,
                  rawPrompt: prompt ?? self.prompt, logicalMessageID: logicalID,
                  destination: .immediate(reservation: reservation))
        }

        func appendHuman(text: String? = nil, id: String? = nil) throws {
            let text = text ?? prompt
            let message = Message(id: id ?? userID, role: .user, content: text,
                parts: MessagePartsBuilder.displayParts(text: text, images: []))
            try #require(bridge.saveMessageReportingFailure(message, sessionId: scope.owner.sessionID))
        }

        func observation() throws -> TaskGuidanceStoredHumanObservation {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: prompt)
        }

        func current(_ witness: CapturedGuidedParentHumanWitness) -> Bool {
            (try? db.isCapturedGuidedParentCurrent(registry, human: witness)) == true
        }

        func bind() throws -> (Intake, Intake.Attempt, Intake.OwnerState) {
            let owner = try self.owner()
            let intake = try #require(try immediate(owner: owner))
            let claim = try #require(intake.claim(.immediate(reservation: reservation), owner: owner,
                userID: userID, rawPrompt: prompt))
            try appendHuman()
            let bound = try #require(intake.complete(claim, outcome: .immediateCommitted, owner: owner,
                observation: try observation(), humanCurrent: current))
            let turn = phases.begin(sessionID: scope.owner.sessionID, assistantID: assistantID)
            let attempt = try #require(intake.bindFirstAttempt(bound, owner: owner,
                turn: turn, phases: phases, humanCurrent: current))
            return (intake, attempt, owner)
        }
    }

    @Test("Only a registered original human Orchestrator Build execution request may mint inactive evidence")
    func originalHumanOnly() throws {
        let f = try Fixture()
        #expect(try f.immediate() != nil)
        for origin in [Receipt.Origin.retry, .automaticAssessment, .toolContinuation, .queuedHuman] {
            #expect(try f.immediate(origin: origin) == nil)
        }
        for mode in [ContextMode.normal, .pointContext] {
            #expect(try f.immediate(owner: f.owner(context: mode)) == nil)
        }
        #expect(try f.immediate(owner: f.owner(mode: .plan)) == nil)
        for text in ["Brainstorm options", "Research the Swift API", " ", "/run", "Do not implement a Swift API"] {
            #expect(try f.immediate(prompt: text) == nil)
        }
        let foreign = try Fixture()
        #expect(try f.immediate(owner: f.owner(registry: foreign.registry)) == nil)
        #expect(f.phases.turn(for: f.scope.owner.sessionID) == nil)
    }

    @Test("One originating reservation may bind one saved human and one first active attempt, never a duplicated callback")
    func immediateOneUse() throws {
        let f = try Fixture()
        let owner = try f.owner()
        let intake = try #require(try f.immediate(owner: owner))
        let sameCell = intake
        #expect(intake.claim(.immediate(reservation: UUID()), owner: owner, userID: f.userID,
            rawPrompt: f.prompt) == nil)
        let claim = try #require(intake.claim(.immediate(reservation: f.reservation), owner: owner,
            userID: f.userID, rawPrompt: f.prompt))
        #expect(sameCell.claim(.immediate(reservation: f.reservation), owner: owner, userID: f.userID,
            rawPrompt: f.prompt) == nil)
        try f.appendHuman()
        let observation = try f.observation()
        let bound = try #require(intake.complete(claim, outcome: .immediateCommitted, owner: owner,
            observation: observation, humanCurrent: f.current))
        #expect(Data(bound.prompt.utf8) == Data(f.prompt.utf8))
        #expect(bound.logicalMessageID == f.logicalID && bound.authored.pending.human.origin == .human)
        #expect(sameCell.complete(claim, outcome: .immediateCommitted, owner: owner,
            observation: observation, humanCurrent: f.current) == nil)
        let turn = f.phases.begin(sessionID: f.scope.owner.sessionID, assistantID: f.assistantID)
        let attempt = try #require(intake.bindFirstAttempt(bound, owner: owner, turn: turn,
            phases: f.phases, humanCurrent: f.current))
        #expect(sameCell.bindFirstAttempt(bound, owner: owner, turn: turn,
            phases: f.phases, humanCurrent: f.current) == nil)
        #expect(intake.isCurrent(attempt, owner: owner, phases: f.phases, humanCurrent: f.current))
    }

    @Test("Byte-exact prompt and actual newest human are necessary; a stale authored observation cannot mint a grant")
    func exactPromptAndNewestHuman() throws {
        let f = try Fixture()
        let owner = try f.owner()
        let intake = try #require(try f.immediate(owner: owner))
        let normalized = f.prompt.precomposedStringWithCanonicalMapping
        #expect(f.prompt == normalized && Data(f.prompt.utf8) != Data(normalized.utf8))
        #expect(intake.claim(.immediate(reservation: f.reservation), owner: owner, userID: f.userID,
            rawPrompt: normalized) == nil)
        #expect(intake.claim(.immediate(reservation: f.reservation), owner: owner, userID: f.userID,
            rawPrompt: f.prompt) == nil)

        let fresh = try #require(try f.immediate(owner: owner))
        let claim = try #require(fresh.claim(.immediate(reservation: f.reservation), owner: owner,
            userID: f.userID, rawPrompt: f.prompt))
        try f.appendHuman()
        let stale = try f.observation()
        try f.appendHuman(text: "A replacement request", id: UUID().uuidString)
        #expect(fresh.complete(claim, outcome: .immediateCommitted, owner: owner,
            observation: stale, humanCurrent: f.current) == nil)
        #expect(fresh.claim(.immediate(reservation: f.reservation), owner: owner, userID: f.userID,
            rawPrompt: f.prompt) == nil)
    }

    @Test("Queue claim nonce is single-use; only an exact acknowledged commit binds a human")
    func queueClaimAndCommit() throws {
        let f = try Fixture()
        let owner = try f.owner()
        let item = UUID()
        let intake = try #require(Intake(owner: owner, origin: .queuedHuman, userID: f.userID,
            rawPrompt: f.prompt, logicalMessageID: f.logicalID, destination: .queued(itemID: item)))
        let wrong = MessageQueue.ProcessingClaim(itemID: UUID())
        #expect(intake.claim(.queued(wrong), owner: owner, userID: f.userID, rawPrompt: f.prompt) == nil)
        let firstQueue = MessageQueue.ProcessingClaim(itemID: item)
        let first = try #require(intake.claim(.queued(firstQueue), owner: owner, userID: f.userID, rawPrompt: f.prompt))
        #expect(intake.claim(.queued(firstQueue), owner: owner, userID: f.userID, rawPrompt: f.prompt) == nil)
        #expect(intake.complete(first, outcome: .queued(.notCommitted), owner: owner,
            observation: nil, humanCurrent: f.current) == nil)
        #expect(intake.claim(.queued(firstQueue), owner: owner, userID: f.userID, rawPrompt: f.prompt) == nil)
        let successor = MessageQueue.ProcessingClaim(itemID: item)
        let second = try #require(intake.claim(.queued(successor), owner: owner, userID: f.userID, rawPrompt: f.prompt))
        // Actual in-memory committed row; the pure policy must still receive the queue acknowledgement separately.
        let message = Message(id: f.userID, role: .user, content: f.prompt,
            parts: MessagePartsBuilder.displayParts(text: f.prompt, images: []))
        _ = try f.bridge.commitNewQueuedHuman(message, scope: f.scope)
        let observed = try f.observation()
        #expect(intake.complete(first, outcome: .queued(.committedAndAcknowledged), owner: owner,
            observation: observed, humanCurrent: f.current) == nil)
        let bound = try #require(intake.complete(second, outcome: .queued(.committedAndAcknowledged), owner: owner,
            observation: observed, humanCurrent: f.current))
        #expect(bound.authored.pending.human.origin == .queuedHuman)
        #expect(intake.complete(second, outcome: .queued(.committedAndAcknowledged), owner: owner,
            observation: observed, humanCurrent: f.current) == nil)
    }

    @Test("An actually committed queued row without claim acknowledgement is never a reusable authority")
    func queueCommitWithoutAcknowledgement() throws {
        let f = try Fixture()
        let owner = try f.owner()
        let item = UUID()
        let intake = try #require(Intake(owner: owner, origin: .queuedHuman, userID: f.userID,
            rawPrompt: f.prompt, logicalMessageID: f.logicalID, destination: .queued(itemID: item)))
        let source = MessageQueue.ProcessingClaim(itemID: item)
        let claim = try #require(intake.claim(.queued(source), owner: owner, userID: f.userID, rawPrompt: f.prompt))
        let message = Message(id: f.userID, role: .user, content: f.prompt,
            parts: MessagePartsBuilder.displayParts(text: f.prompt, images: []))
        _ = try f.bridge.commitNewQueuedHuman(message, scope: f.scope)
        let observed = try f.observation()
        #expect(intake.complete(claim, outcome: .queued(.committedWithoutAcknowledgement), owner: owner,
            observation: observed, humanCurrent: f.current) == nil)
        #expect(intake.complete(claim, outcome: .queued(.committedAndAcknowledged), owner: owner,
            observation: observed, humanCurrent: f.current) == nil)
        #expect(intake.claim(.queued(MessageQueue.ProcessingClaim(itemID: item)), owner: owner,
            userID: f.userID, rawPrompt: f.prompt) == nil)
    }

    private enum Invalidator: CaseIterable, Sendable {
        case otherRegistry, otherBridge, modeChanged, routeEpoch, modeEpoch, newerHuman, stop
    }

    @Test("Observed losing owner, mode/route revision, newer human or Stop permanently retires phase-bound evidence",
          arguments: Invalidator.allCases)
    private func retiresOnInvalidator(event: Invalidator) throws {
        let f = try Fixture()
        let (intake, attempt, owner) = try f.bind()
        var changed = owner
        switch event {
        case .otherRegistry: changed = try f.owner(registry: Fixture().registry)
        case .otherBridge: changed = try f.owner(bridge: DatabaseBridge(db: f.db,
            projectHomeDirectory: URL(fileURLWithPath: "/synthetic/foreign-bridge")))
        case .modeChanged: changed = try f.owner(context: .normal)
        case .routeEpoch: changed = try f.owner(routeRevision: UUID())
        case .modeEpoch: changed = try f.owner(modeRevision: UUID())
        case .newerHuman: try f.appendHuman(text: "A newer actual human", id: UUID().uuidString)
        case .stop: #expect(f.phases.move(to: .cancelled, for: attempt.turn))
        }
        #expect(!intake.isCurrent(attempt, owner: changed, phases: f.phases, humanCurrent: f.current))
        #expect(!intake.isCurrent(attempt, owner: owner, phases: f.phases, humanCurrent: f.current))
        #expect(intake.claim(.immediate(reservation: f.reservation), owner: owner,
            userID: f.userID, rawPrompt: f.prompt) == nil)
    }

    @Test("Serve busy exact continuing request moves one existing receipt to a new attempt; an old callback cannot revive or retire it")
    func serveBusySameOriginal() throws {
        let f = try Fixture()
        let (intake, first, owner) = try f.bind()
        try #require(f.phases.move(to: .retrying(attempt: 1, at: Date()), for: first.turn))
        var continuations = 0
        let second = try #require(intake.rebindServeBusy(first, logicalMessageID: f.logicalID,
            phases: f.phases, revalidateOwner: { owner }, humanCurrent: f.current) { original in
            continuations += 1
            return f.phases.begin(sessionID: original.sessionID, assistantID: original.assistantID, continuing: original)
        })
        #expect(continuations == 1)
        #expect(second.turn.ordinaryWireAttemptID != first.turn.ordinaryWireAttemptID)
        #expect(second.turn.assistantID == first.turn.assistantID)
        #expect(!intake.isCurrent(first, owner: owner, phases: f.phases, humanCurrent: f.current))
        #expect(intake.rebindServeBusy(first, logicalMessageID: f.logicalID, phases: f.phases,
            revalidateOwner: { owner }, humanCurrent: f.current, continueExistingTurn: { _ in
                continuations += 1
                return nil
            }) == nil)
        #expect(continuations == 1)
        #expect(intake.isCurrent(second, owner: owner, phases: f.phases, humanCurrent: f.current))
        #expect(try f.db.getMessagesBySession(sessionId: f.scope.owner.sessionID).filter { $0.role == "user" }.count == 1)
    }

    private enum RetryChange: CaseIterable, Equatable, Sendable {
        case logicalMessage, assistant, chat, reusedAttempt, changedOwner, retiredDuring, stoppedBefore, nonServe
    }

    @Test("Busy continuation rejects a new logical request, old or foreign attempt, changed owner, and cancellation",
          arguments: RetryChange.allCases)
    private func serveBusyChanged(event: RetryChange) throws {
        let f = try Fixture(serve: event != .nonServe)
        let (intake, first, owner) = try f.bind()
        try #require(f.phases.move(to: .retrying(attempt: 1, at: Date()), for: first.turn))
        if event == .stoppedBefore { try #require(f.phases.move(to: .cancelled, for: first.turn)) }
        let fresh = try f.owner(routeRevision: UUID())
        var current = owner
        var continued = 0
        let result = intake.rebindServeBusy(first,
            logicalMessageID: event == .logicalMessage ? UUID().uuidString : f.logicalID, phases: f.phases,
            revalidateOwner: { current }, humanCurrent: f.current) { original in
            continued += 1
            if event == .reusedAttempt { return original }
            if event == .changedOwner { current = fresh }
            if event == .retiredDuring { intake.retire() }
            if event == .chat {
                return f.phases.begin(sessionID: "Foreign chat", assistantID: original.assistantID)
            }
            let assistant = event == .assistant ? "Foreign assistant" : original.assistantID
            return f.phases.begin(sessionID: original.sessionID, assistantID: assistant, continuing: original)
        }
        #expect(result == nil)
        #expect(continued == ([.logicalMessage, .stoppedBefore, .nonServe].contains(event) ? 0 : 1))
        #expect(!intake.isCurrent(first, owner: owner, phases: f.phases, humanCurrent: f.current))
        #expect(intake.rebindServeBusy(first, logicalMessageID: f.logicalID, phases: f.phases,
            revalidateOwner: { owner }, humanCurrent: f.current, continueExistingTurn: { _ in nil }) == nil)
    }
}
