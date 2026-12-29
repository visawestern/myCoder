import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("G-A1 exact guidance owner receipt, not active UI admission")
struct TaskGuidanceOwnerReceiptTests {
    private typealias Gate = TaskGuidanceOwnerReceipt
    private typealias Owner = TaskGuidanceProfileSelection.ContinuationOwner

    @MainActor
    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let phases = TurnPhaseCenter()
        let owner: Owner
        let stored: OrdinaryStoredHistoryOwner
        let stamp: LocalCommandStorageStamp
        let backendProject = UUID()
        let backendChat: UInt64 = 7
        let route: Gate.RouteIdentity
        let stage = TaskGuidanceStageContext(scope: .existingChange, stage: .implementAtom, dependenciesVerified: true)
        let userID = "human-row"
        let assistantID = "assistant-row"
        let prompt = "Implement a Swift API e\u{0301}"

        init(standalone: Bool = false) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let project = standalone ? ChatSession.standaloneProjectKey : "synthetic-project"
            let directory = standalone ? "" : "/synthetic/ga1"
            if !standalone { try db.insertProject(id: project, name: "Synthetic", path: directory) }
            let session = "synthetic-chat"
            try db.insertSession(id: session, projectId: project, title: "Synthetic", directory: directory)
            let generation = try #require(db.startupReadReceipt)
            let saved = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory, expectedGeneration: generation)
            self.db = db
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/ga1"))
            stored = saved.owner
            stamp = saved.storage
            owner = .init(sceneID: UUID(), sceneVisit: UUID(), feedVisit: UUID(), databaseVisit: UUID(),
                sessionID: Data(session.utf8), projectRoot: standalone ? nil : Data(directory.utf8), taskID: UUID())
            route = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
                apiKey: "SYNTHETIC_NOT_CAPTURED", model: "fixture-model"), providerID: "fixture-provider", modelID: "fixture-model"))
        }

        func scope(owner replacement: Owner? = nil, backendProject project: UUID? = nil,
                   backendChat chat: UInt64? = nil, bridge incoming: DatabaseBridge? = nil,
                   stamp newStamp: LocalCommandStorageStamp? = nil, context: ContextMode = .normal,
                   mode: AgentMode = .build, route newRoute: Gate.RouteIdentity? = nil,
                   stage newStage: TaskGuidanceStageContext? = nil, verifiedStack: String = "Swift 6") throws -> Gate.Scope {
            try #require(Gate.Scope(owner: replacement ?? owner, backendProjectEpoch: project ?? backendProject,
                backendChatEpoch: chat ?? backendChat, bridge: ObjectIdentifier(incoming ?? bridge), storedOwner: stored,
                storage: newStamp ?? stamp, contextMode: context, agentMode: mode, route: newRoute ?? route,
                stage: newStage ?? stage, verifiedStack: verifiedStack))
        }

        func changedOwner(scene: UUID? = nil, sceneVisit: UUID? = nil, feed: UUID? = nil,
                          database: UUID? = nil, task: UUID? = nil) -> Owner {
            .init(sceneID: scene ?? owner.sceneID, sceneVisit: sceneVisit ?? owner.sceneVisit,
                feedVisit: feed ?? owner.feedVisit, databaseVisit: database ?? owner.databaseVisit,
                sessionID: owner.sessionID, projectRoot: owner.projectRoot, taskID: task ?? owner.taskID)
        }

        func appendUser(role: String = "user", body: String? = nil) throws {
            let text = body ?? prompt
            if role == "user" {
                // Same actual early DirectSend user construction and bridge serializer.
                let message = Message(id: userID, role: .user, content: text,
                    parts: MessagePartsBuilder.displayParts(text: text, images: []))
                try #require(!message.isFinished)
                try #require(bridge.saveMessageReportingFailure(message, sessionId: stored.sessionID))
            } else {
                try db.insertMessage(id: userID, sessionId: stored.sessionID, role: role, content: text)
            }
        }

        func appendShell() throws {
            try db.insertMessage(id: assistantID, sessionId: stored.sessionID, role: "assistant", content: "", isFinished: false)
        }

        func snapshot() throws -> OrdinaryStoredHistorySnapshot {
            try db.readOrdinaryStoredHistory(owner: stored, expectedStorage: stamp, includeOrdinaryWireLedger: true)
        }
    }

    @Test("Human and queued capture create no attempt; retry, automatic assessment and tool follow-on cannot mint a new human request")
    func originalHumanProvenance() throws {
        let f = try Fixture()
        let s = try f.scope()
        #expect(f.phases.turn(for: f.stored.sessionID) == nil)
        let pending = try #require(Gate.capture(scope: s, origin: .human, userID: f.userID, prompt: f.prompt))
        let queued = try #require(Gate.capture(scope: s, origin: .queuedHuman, userID: f.userID, prompt: f.prompt))
        #expect(pending.human.promptSHA256 == queued.human.promptSHA256)
        #expect(queued.human.origin == .queuedHuman)
        for origin in [Gate.Origin.retry, .automaticAssessment, .toolContinuation] {
            #expect(Gate.capture(scope: s, origin: origin, userID: f.userID, prompt: f.prompt) == nil)
        }
        #expect(Gate.capture(scope: s, origin: .human, userID: "", prompt: f.prompt) == nil)
        #expect(Gate.capture(scope: s, origin: .human, userID: f.userID, prompt: " \n ") == nil)
        #expect(f.phases.turn(for: f.stored.sessionID) == nil)
    }

    @Test("Exact pre-admission owner declines scene/backend/feed/database/task ABA, mode, route, changed stage and Unicode text")
    func staleScopeAndRequest() throws {
        let f = try Fixture()
        let s = try f.scope()
        let pending = try #require(Gate.capture(scope: s, origin: .human, userID: f.userID, prompt: f.prompt))
        #expect(pending.matchesBeforeAdmission(scope: s, userID: f.userID, prompt: f.prompt))
        let otherBridge = DatabaseBridge(db: f.db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/ga1"))
        let changedRoute = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:2/v1",
            apiKey: nil, model: "fixture-model"), providerID: "fixture-provider", modelID: "fixture-model"))
        let changed = try [
            f.scope(owner: f.changedOwner(scene: UUID())), f.scope(owner: f.changedOwner(sceneVisit: UUID())),
            f.scope(owner: f.changedOwner(feed: UUID())), f.scope(owner: f.changedOwner(database: UUID())),
            f.scope(owner: f.changedOwner(task: UUID())), f.scope(backendProject: UUID()),
            f.scope(backendChat: f.backendChat + 2), f.scope(bridge: otherBridge),
            f.scope(context: .pointContext), f.scope(context: .orchestrator), f.scope(mode: .plan),
            f.scope(route: changedRoute), f.scope(stage: .init(scope: .existingChange, stage: .verifyAtom)),
            f.scope(verifiedStack: "Rust")
        ]
        for current in changed {
            #expect(!pending.matchesBeforeAdmission(scope: current, userID: f.userID, prompt: f.prompt))
        }
        #expect(!pending.matchesBeforeAdmission(scope: s, userID: "foreign-row", prompt: f.prompt))
        #expect(!pending.matchesBeforeAdmission(scope: s, userID: f.userID, prompt: "Implement a Swift API é"))
        // Real same-generation schema cookie change is not a new visible owner.
        let sql = try #require(f.db.db)
        try sql.execute("CREATE TABLE synthetic_guidance_schema_change(id INTEGER)")
        let generation = try #require(f.db.startupReadReceipt)
        let nextStamp = try #require(f.db.localCommandStorageStamp(expectedGeneration: generation))
        #expect(nextStamp != f.stamp)
        let changedSchema = try f.scope(stamp: nextStamp)
        #expect(!pending.matchesBeforeAdmission(scope: changedSchema, userID: f.userID, prompt: f.prompt))
        // A different private prepared database also cannot revive the capture.
        let replacement = DatabaseManager.createInMemory()
        let replacementGeneration = try #require(replacement.startupReadReceipt)
        let replacementStamp = try #require(replacement.localCommandStorageStamp(expectedGeneration: replacementGeneration))
        #expect(replacementStamp != nextStamp)
        let changedDatabase = try f.scope(stamp: replacementStamp)
        #expect(!pending.matchesBeforeAdmission(scope: changedDatabase, userID: f.userID, prompt: f.prompt))
    }

    @Test("Exact captured route/provider/model and saved chat cannot alias through equal text, credentials or another workspace")
    func distinctRouteAndChat() throws {
        let f = try Fixture()
        let scope = try f.scope()
        let pending = try #require(Gate.capture(scope: scope, origin: .human, userID: f.userID, prompt: f.prompt))
        let keyRotation = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: "OTHER_SYNTHETIC_KEY", model: "fixture-model"), providerID: "fixture-provider", modelID: "fixture-model"))
        #expect(keyRotation == f.route)
        #expect(Gate.RouteIdentity(route: .none, providerID: "fixture-provider", modelID: "fixture-model") == nil)
        #expect(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil,
            model: "é"), providerID: "fixture-provider", modelID: "e\u{0301}") == nil)
        let otherProvider = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: nil, model: "fixture-model"), providerID: "another-provider", modelID: "fixture-model"))
        let otherModel = try #require(Gate.RouteIdentity(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: nil, model: "other-model"), providerID: "fixture-provider", modelID: "other-model"))
        let serve = try #require(Gate.RouteIdentity(route: .mimoServe, providerID: "fixture-provider", modelID: "fixture-model"))
        for route in [otherProvider, otherModel, serve] {
            let changed = try f.scope(route: route)
            #expect(!pending.matchesBeforeAdmission(scope: changed, userID: f.userID, prompt: f.prompt))
        }
        try f.db.insertSession(id: "foreign-chat", projectId: f.stored.storedProjectID,
            title: "Foreign synthetic", directory: f.stored.storedDirectory)
        let generation = try #require(f.db.startupReadReceipt)
        let foreign = try f.db.readOrdinaryHistoryScope(sessionID: "foreign-chat",
            expectedDirectory: f.stored.storedDirectory, expectedGeneration: generation)
        #expect(Gate.Scope(owner: f.owner, backendProjectEpoch: f.backendProject, backendChatEpoch: f.backendChat,
            bridge: ObjectIdentifier(f.bridge), storedOwner: foreign.owner, storage: foreign.storage,
            contextMode: .normal, agentMode: .build, route: f.route, stage: f.stage, verifiedStack: "Swift 6") == nil)
        let foreignOwner = Owner(sceneID: f.owner.sceneID, sceneVisit: f.owner.sceneVisit,
            feedVisit: f.owner.feedVisit, databaseVisit: f.owner.databaseVisit, sessionID: Data("foreign-chat".utf8),
            projectRoot: f.owner.projectRoot, taskID: f.owner.taskID)
        let foreignScope = try #require(Gate.Scope(owner: foreignOwner, backendProjectEpoch: f.backendProject,
            backendChatEpoch: f.backendChat, bridge: ObjectIdentifier(f.bridge), storedOwner: foreign.owner,
            storage: foreign.storage, contextMode: .normal, agentMode: .build, route: f.route,
            stage: f.stage, verifiedStack: "Swift 6"))
        #expect(!pending.matchesBeforeAdmission(scope: foreignScope, userID: f.userID, prompt: f.prompt))
        let wrongRoot = Owner(sceneID: f.owner.sceneID, sceneVisit: f.owner.sceneVisit, feedVisit: f.owner.feedVisit,
            databaseVisit: f.owner.databaseVisit, sessionID: f.owner.sessionID,
            projectRoot: Data("/synthetic/foreign-root".utf8), taskID: f.owner.taskID)
        #expect(Gate.Scope(owner: wrongRoot, backendProjectEpoch: f.backendProject, backendChatEpoch: f.backendChat,
            bridge: ObjectIdentifier(f.bridge), storedOwner: f.stored, storage: f.stamp, contextMode: .normal,
            agentMode: .build, route: f.route, stage: f.stage, verifiedStack: "Swift 6") == nil)
    }

    @Test("Binding requires actual saved latest human and exact live shell; follow-ons retain, a successor cannot reuse the old nonce")
    func bindAndRetainOriginal() throws {
        let f = try Fixture(standalone: true)
        let s = try f.scope()
        let unrelatedDirectory = OrdinaryStoredHistoryOwner(sessionID: f.stored.sessionID,
            storedProjectID: f.stored.storedProjectID, storedDirectory: "/synthetic/not-projectless")
        #expect(Gate.Scope(owner: f.owner, backendProjectEpoch: f.backendProject, backendChatEpoch: f.backendChat,
            bridge: ObjectIdentifier(f.bridge), storedOwner: unrelatedDirectory, storage: f.stamp, contextMode: .normal,
            agentMode: .build, route: f.route, stage: f.stage, verifiedStack: "Swift 6") == nil)
        let pending = try #require(Gate.capture(scope: s, origin: .human, userID: f.userID, prompt: f.prompt))
        try f.appendUser()
        let beforeShell = try f.snapshot()
        let actualHuman = try #require(beforeShell.entries.first)
        #expect(!actualHuman.record.isFinished && actualHuman.parts.count == 1)
        #expect(actualHuman.parts.first?.content?.utf8.elementsEqual(f.prompt.utf8) == true)
        let authored = try #require(Gate.observePersistedHuman(pending, scope: s, snapshot: beforeShell))
        #expect(f.phases.turn(for: f.stored.sessionID) == nil)
        let turn = f.phases.begin(sessionID: f.stored.sessionID, assistantID: f.assistantID)
        #expect(Gate.bind(authored, scope: s, snapshot: beforeShell, turn: turn, phases: f.phases) == nil)
        try f.appendShell()
        let snapshot = try f.snapshot()
        #expect(Gate.observePersistedHuman(pending, scope: s, snapshot: snapshot) == nil)
        let boundValue = Gate.bind(authored, scope: s, snapshot: snapshot, turn: turn, phases: f.phases)
        let bound = try #require(boundValue)
        #expect(bound.attemptID == turn.ordinaryWireAttemptID)
        #expect(bound.matchesRetained(scope: s, snapshot: snapshot, turn: turn, phases: f.phases))
        let visible = try f.scope(owner: f.changedOwner(sceneVisit: UUID()), backendChat: f.backendChat + 2)
        #expect(!pending.matchesBeforeAdmission(scope: visible, userID: f.userID, prompt: f.prompt))
        #expect(!bound.matchesRetained(scope: visible, snapshot: snapshot, turn: turn, phases: f.phases))
        // The already admitted background turn still retains its captured scope.
        #expect(bound.matchesRetained(scope: s, snapshot: snapshot, turn: turn, phases: f.phases))
        for origin in [Gate.Origin.retry, .automaticAssessment, .toolContinuation] {
            let original = bound.originalForFollowOn(origin: origin, userID: f.userID, prompt: f.prompt)
            #expect(original == pending.human)
            #expect(bound.originalForFollowOn(origin: origin, userID: f.userID, prompt: "Continue work") == nil)
        }
        #expect(bound.originalForFollowOn(origin: .human, userID: f.userID, prompt: f.prompt) == nil)
        let validPlan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: f.prompt, mode: .build,
            taskOwner: f.owner, context: f.stage, verifiedStack: "Swift 6")
        let changedPlan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement another API", mode: .build,
            taskOwner: f.owner, context: f.stage, verifiedStack: "Swift 6")
        #expect(bound.identifies(validPlan))
        #expect(!bound.identifies(changedPlan))
        let wrongStack = TaskGuidanceCardPlan.prepare(latestHumanPrompt: f.prompt, mode: .build,
            taskOwner: f.owner, context: f.stage, verifiedStack: "Rust")
        #expect(!bound.identifies(wrongStack))
        let successor = f.phases.begin(sessionID: f.stored.sessionID, assistantID: f.assistantID)
        #expect(!bound.matchesRetained(scope: s, snapshot: snapshot, turn: turn, phases: f.phases))
        #expect(!bound.matchesRetained(scope: s, snapshot: snapshot, turn: successor, phases: f.phases))
        #expect(successor.ordinaryWireAttemptID != bound.attemptID)
    }

    @Test("Actual bounded latest-human observation is the same provisional receipt as the raw snapshot",
          arguments: [false, true])
    func boundedAuthoredEquivalent(standalone: Bool) async throws {
        let f = try Fixture(standalone: standalone)
        let scope = try f.scope()
        try f.db.insertMessage(id: "older-human", sessionId: f.stored.sessionID, role: "user", content: "Older")
        try f.db.insertMessage(id: "older-answer", sessionId: f.stored.sessionID, role: "assistant", content: "Answer")
        try f.appendUser()
        let sync = try f.db.readTaskGuidanceLatestHuman(owner: f.stored, expectedStorage: f.stamp,
            userID: f.userID, rawAuthoredText: f.prompt)
        let observed = try await f.bridge.prepareTaskGuidanceLatestHuman(owner: f.stored, expectedStorage: f.stamp,
            userID: f.userID, rawAuthoredText: f.prompt)
        let full = try f.snapshot()
        try #require(full.entries.count == 3)
        #expect(!observed.record.isFinished && observed.parts.count == 1)
        #expect(observed.rowID == sync.rowID && observed.createdAtSeconds == sync.createdAtSeconds)
        for origin in [Gate.Origin.human, .queuedHuman] {
            let pending = try #require(Gate.capture(scope: scope, origin: origin, userID: f.userID, prompt: f.prompt))
            let oldStyle = try #require(Gate.observePersistedHuman(pending, scope: scope, snapshot: full))
            let localStyle = try #require(Gate.observePersistedHuman(pending, scope: scope, observation: observed))
            #expect(localStyle == oldStyle)
            #expect(Gate.observePersistedHuman(pending, scope: scope, observation: sync) == localStyle)
        }
        #expect(f.phases.turn(for: f.stored.sessionID) == nil)
    }

    @Test("Bounded authored receipt refuses changed scope, genuine foreign rows, edits and replaced display identity")
    func boundedAuthoredAttribution() throws {
        let f = try Fixture()
        let scope = try f.scope()
        let pending = try #require(Gate.capture(scope: scope, origin: .human, userID: f.userID, prompt: f.prompt))
        try f.appendUser()
        let first = try f.db.readTaskGuidanceLatestHuman(owner: f.stored, expectedStorage: f.stamp,
            userID: f.userID, rawAuthoredText: f.prompt)
        let original = try #require(Gate.observePersistedHuman(pending, scope: scope, observation: first))
        let changedVisit = try f.scope(backendChat: f.backendChat + 2)
        #expect(Gate.observePersistedHuman(pending, scope: changedVisit, observation: first) == nil)
        let foreign = try Fixture()
        try foreign.appendUser()
        let foreignRow = try foreign.db.readTaskGuidanceLatestHuman(owner: foreign.stored, expectedStorage: foreign.stamp,
            userID: foreign.userID, rawAuthoredText: foreign.prompt)
        #expect(foreignRow.owner == first.owner && foreignRow.storage != first.storage)
        #expect(Gate.observePersistedHuman(pending, scope: scope, observation: foreignRow) == nil)
        let sql = try #require(f.db.db)
        let edited = "Implement a Swift API é"
        try sql.run("UPDATE messages SET content=? WHERE id=?", edited, f.userID)
        try sql.run("UPDATE message_parts SET content=? WHERE message_id=?", edited, f.userID)
        let editedRow = try f.db.readTaskGuidanceLatestHuman(owner: f.stored, expectedStorage: f.stamp,
            userID: f.userID, rawAuthoredText: edited)
        #expect(Gate.observePersistedHuman(pending, scope: scope, observation: editedRow) == nil)
        try sql.run("UPDATE messages SET content=? WHERE id=?", f.prompt, f.userID)
        try f.db.deleteMessageParts(messageId: f.userID)
        try f.db.insertMessagePart(id: "replacement-bounded-display", messageId: f.userID,
            type: "text", content: f.prompt, sequenceOrder: 0)
        let replacement = try f.db.readTaskGuidanceLatestHuman(owner: f.stored, expectedStorage: f.stamp,
            userID: f.userID, rawAuthoredText: f.prompt)
        let replacementReceipt = try #require(Gate.observePersistedHuman(pending, scope: scope, observation: replacement))
        #expect(replacement.rowID == first.rowID && replacementReceipt != original)
        // Only a later independently admitted live shell may bind the
        // actual provisional observation; its old text part is not revived.
        let turn = f.phases.begin(sessionID: f.stored.sessionID, assistantID: f.assistantID)
        try f.appendShell()
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            _ = try f.db.readTaskGuidanceLatestHuman(owner: f.stored, expectedStorage: f.stamp,
                userID: f.userID, rawAuthoredText: f.prompt)
        }
        let afterShell = try f.snapshot()
        #expect(Gate.bind(original, scope: scope, snapshot: afterShell, turn: turn, phases: f.phases) == nil)
        #expect(Gate.bind(replacementReceipt, scope: scope, snapshot: afterShell, turn: turn, phases: f.phases) != nil)
    }

    @Test("Assistant/system attribution and edited raw human or trailing replacement cannot bind or retain")
    func rawRowAttribution() throws {
        let f = try Fixture()
        let s = try f.scope()
        let pending = try #require(Gate.capture(scope: s, origin: .human, userID: f.userID, prompt: f.prompt))
        try f.appendUser(role: "system")
        let incorrect = try f.snapshot()
        #expect(Gate.observePersistedHuman(pending, scope: s, snapshot: incorrect) == nil)
        let sql = try #require(f.db.db)
        try sql.run("UPDATE messages SET role='user' WHERE id=?", f.userID)
        try f.db.insertMessagePart(id: "exact-display", messageId: f.userID, type: "text",
            content: f.prompt, sequenceOrder: 0)
        let beforeShell = try f.snapshot()
        let authored = try #require(Gate.observePersistedHuman(pending, scope: s, snapshot: beforeShell))
        let turn = f.phases.begin(sessionID: f.stored.sessionID, assistantID: f.assistantID)
        try f.appendShell()
        try sql.run("UPDATE messages SET content='prior result' WHERE id=?", f.assistantID)
        let executed = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: executed, turn: turn, phases: f.phases) == nil)
        try sql.run("UPDATE messages SET content='' WHERE id=?", f.assistantID)
        let interruptedMetadata = try #require(MessageMetadataCodec.encode(sendInfo: nil, contextSummary: nil, wasInterrupted: true))
        try sql.run("UPDATE messages SET metadata=? WHERE id=?", interruptedMetadata, f.assistantID)
        let interruptedShell = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: interruptedShell, turn: turn, phases: f.phases) == nil)
        try sql.run("UPDATE messages SET metadata=NULL WHERE id=?", f.assistantID)
        try sql.run("UPDATE messages SET metadata=? WHERE id=?", interruptedMetadata, f.userID)
        let interruptedHuman = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: interruptedHuman, turn: turn, phases: f.phases) == nil)
        try sql.run("UPDATE messages SET metadata=NULL WHERE id=?", f.userID)
        try sql.run("UPDATE messages SET prompt_tokens=1 WHERE id=?", f.userID)
        let responseUsage = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: responseUsage, turn: turn, phases: f.phases) == nil)
        try sql.run("UPDATE messages SET prompt_tokens=NULL WHERE id=?", f.userID)
        try sql.run("UPDATE messages SET is_finished=0 WHERE id=?", f.userID)
        let unfinished = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: unfinished, turn: turn, phases: f.phases) != nil)
        try f.db.deleteMessageParts(messageId: f.userID)
        try f.db.insertMessagePart(id: "exact-display", messageId: f.userID, type: "text",
            content: "Implement a Swift API é", sequenceOrder: 0)
        let wrongDisplay = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: wrongDisplay, turn: turn, phases: f.phases) == nil)
        try f.db.deleteMessageParts(messageId: f.userID)
        try f.db.insertMessagePart(id: "replacement-display", messageId: f.userID, type: "text",
            content: f.prompt, sequenceOrder: 0)
        let replacementDisplay = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: replacementDisplay, turn: turn, phases: f.phases) == nil)
        try f.db.deleteMessageParts(messageId: f.userID)
        try f.db.insertMessagePart(id: "exact-display", messageId: f.userID, type: "text",
            content: f.prompt, sequenceOrder: 0)
        let textOnly = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: textOnly, turn: turn, phases: f.phases) != nil)
        try f.db.insertMessagePart(id: "unattested-part", messageId: f.userID, type: "image",
            content: "synthetic attachment", sequenceOrder: 1)
        let unattested = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: unattested, turn: turn, phases: f.phases) == nil)
        try f.db.deleteMessageParts(messageId: f.userID)
        try f.db.insertMessagePart(id: "exact-display", messageId: f.userID, type: "text",
            content: f.prompt, sequenceOrder: 0)
        let valid = try f.snapshot()
        let boundValue = Gate.bind(authored, scope: s, snapshot: valid, turn: turn, phases: f.phases)
        let bound = try #require(boundValue)
        try sql.run("UPDATE messages SET metadata=? WHERE id=?", interruptedMetadata, f.assistantID)
        let stoppedAfterBinding = try f.snapshot()
        #expect(!bound.matchesRetained(scope: s, snapshot: stoppedAfterBinding, turn: turn, phases: f.phases))
        try sql.run("UPDATE messages SET metadata=NULL WHERE id=?", f.assistantID)
        try sql.run("UPDATE messages SET content=? WHERE id=?", "Implement a Swift API é", f.userID)
        let edited = try f.snapshot()
        #expect(Gate.bind(authored, scope: s, snapshot: edited, turn: turn, phases: f.phases) == nil)
        #expect(!bound.matchesRetained(scope: s, snapshot: edited, turn: turn, phases: f.phases))
        try sql.run("UPDATE messages SET content=? WHERE id=?", f.prompt, f.userID)
        try f.db.insertMessage(id: "late-human", sessionId: f.stored.sessionID, role: "user", content: f.prompt)
        let later = try f.snapshot()
        #expect(!bound.matchesRetained(scope: s, snapshot: later, turn: turn, phases: f.phases))
    }
}
