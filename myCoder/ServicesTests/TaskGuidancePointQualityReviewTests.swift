import Foundation
import SQLite
import Testing
import MyCoderStorageTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("G-A6 exact completed Point and Orchestrator quality review")
struct TaskGuidancePointQualityReviewTests {
    @MainActor private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let owner: OrdinaryStoredHistoryOwner
        let predecessor: OrdinaryStoredHistoryScope
        let report: ContextAssemblyReport?
        let scope: TaskGuidanceOwnerReceipt.Scope
        let phases = TurnPhaseCenter()
        let turn: TurnPhaseCenter.Turn
        let receipt: PointDispatchedTaskGuidanceReviewReceipt
        let stored: TaskGuidancePointStoredObservation
        let expected: TaskGuidancePointExpected
        let answer = "Synthetic reviewed answer."
        let user: Message

        @MainActor init(mode: ContextMode, scratch: URL? = nil, withReport: Bool = false) throws {
            let db: DatabaseManager
            let root: String
            let home: URL
            if let scratch {
                let file = scratch.appendingPathComponent("point-review.sqlite")
                db = DatabaseManager(preparingAt: file)
                try #require(!db.isInMemory && db.dbPath == file.path)
                let project = scratch.appendingPathComponent("Project", isDirectory: true)
                try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
                root = project.path
                home = scratch
            } else {
                db = DatabaseManager.createInMemory()
                try #require(db.isInMemory && db.dbPath == ":memory:")
                root = "/synthetic-point-review-" + UUID().uuidString
                home = URL(fileURLWithPath: root)
            }
            let report = withReport ? ContextAssemblyReport(entries: [], summary: "Exact retained synthetic compiler report.") : nil
            let session = "chat-point-review"
            try db.insertProject(id: root, name: "Fixture", path: root)
            try db.insertSession(id: session, projectId: root, title: "Fixture", directory: root)
            let generation = try #require(db.startupReadReceipt)
            let saved = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
            let task = UUID()
            let identity = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
                feedVisit: UUID(), databaseVisit: generation.guidanceVisitIdentity, sessionID: Data(session.utf8),
                projectRoot: Data(root.utf8), taskID: task)
            let route = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(
                baseURL: "https://point-review.invalid/v1", apiKey: nil, model: "fixture-model"),
                providerID: "fixture-provider", modelID: "fixture-model"))
            let scope = try #require(TaskGuidanceOwnerReceipt.Scope(owner: identity, backendProjectEpoch: UUID(),
                backendChatEpoch: 7, bridge: ObjectIdentifier(bridge), storedOwner: saved.owner, storage: saved.storage,
                contextMode: mode, agentMode: .build, route: route, stage: TaskGuidanceStageContext(), verifiedStack: nil))
            let prompt = "Brainstorm design ideas"
            let pending = try #require(TaskGuidanceOwnerReceipt.capture(scope: scope, origin: .human,
                userID: task.uuidString, prompt: prompt))
            var user = Message(id: task.uuidString, role: .user, content: prompt,
                parts: MessagePartsBuilder.displayParts(text: prompt, images: []))
            try #require(bridge.saveMessageReportingFailure(user, sessionId: session))
            let first = try db.readTaskGuidanceLatestHuman(owner: saved.owner, expectedStorage: saved.storage,
                userID: user.id, rawAuthoredText: prompt)
            let authored = try #require(TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: scope, observation: first))
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build, taskOwner: identity)
            let date = Date(timeIntervalSince1970: 100)
            let snapshot = PointRequestSnapshot(requestID: "request-point", userID: user.id, assistantID: "assistant-point",
                mode: mode, recordedAt: date, sessionID: session, projectRoot: root, prompt: prompt,
                materials: [], sources: [], omitted: 0)
            let audit = "Synthetic compiled context: untrusted data, not a new human request."
            let summary = "Fixture context summary."
            var info = MessageSendInfo(modelID: "fixture-model", providerID: "fixture-provider", tools: [], sentAt: date)
            info.pointRequest = snapshot
            info.recordedContextCollection = .init(mode: mode, enteredPointCollection: true, observedAt: date)
            user.sendInfo = info
            user.contextSummary = summary
            user.parts += [.compiledContext(audit)]
            try #require(bridge.saveMessageReportingFailure(user, sessionId: session))
            let initialParts: [MessagePartContent] = report.map { [.contextAssembly($0)] } ?? []
            try #require(bridge.saveMessageReportingFailure(Message(id: "assistant-point", role: .assistant,
                content: "", isStreaming: true, parts: initialParts), sessionId: session))
            let expected = TaskGuidancePointExpected(request: snapshot, rawPrompt: prompt, compiledContext: audit,
                contextSummary: summary, knownNotice: nil, assistantReport: report)
            let stored = try db.readTaskGuidancePointStored(owner: saved.owner, expectedStorage: saved.storage, expected: expected)
            let turn = phases.begin(sessionID: session, assistantID: "assistant-point")
            #expect(PointDispatchedTaskGuidanceReviewReceipt(authored: authored, plan: plan, stored: stored,
                expected: expected, turn: turn, physicallyStarted: false) == nil)
            let receipt = try #require(PointDispatchedTaskGuidanceReviewReceipt(authored: authored, plan: plan,
                stored: stored, expected: expected, turn: turn, physicallyStarted: true))
            self.db = db
            self.bridge = bridge
            owner = saved.owner
            predecessor = saved
            self.report = report
            self.scope = scope
            self.turn = turn
            self.receipt = receipt
            self.stored = stored
            self.expected = expected
            self.user = user
        }

        @MainActor func current(_ visible: String? = nil) -> TaskGuidanceQualityReviewCapture? {
            receipt.completedCapture(bridge: bridge, turn: turn, phases: phases,
                visibleAnswer: visible ?? answer, planItems: [])
        }

        @MainActor func complete() throws {
            try #require(phases.move(to: .requesting, for: turn))
            var parts: [MessagePartContent] = report.map { [.contextAssembly($0)] } ?? []
            parts += [.toolCall(name: "read_file", args: "fixture.txt", result: "verified fixture", callID: "call"), .text(answer)]
            let row = Message(id: "assistant-point", role: .assistant, content: answer, parts: parts,
                reasoning: "Fixture reasoning", isFinished: true)
            try #require(bridge.saveMessageReportingFailure(row, sessionId: owner.sessionID))
            #expect(current() == nil) // A saved body alone is not the successful completed attempt.
            try #require(phases.move(to: .finished, for: turn))
        }
    }

    @Test("Actual saved compiled request and completed point pair produce typed review only; no ordinary ledger",
          arguments: [ContextMode.pointContext, .orchestrator])
    func exactCompletedPair(mode: ContextMode) async throws {
        let f = try Fixture(mode: mode)
        #expect(f.current() == nil)
        try f.complete()
        let capture = try #require(f.current())
        #expect(capture.latestHumanPrompt == f.user.content && capture.answer == f.answer)
        #expect(capture.toolEvidence.contains("verified fixture"))
        #expect(capture.receipt.recommendation.recommendedProfile == .brainstorm)
        #expect(capture.acceptance.isEmpty && !f.receipt.mayUseProjectPlan)
        #expect(f.current("Wrong body") == nil)
        var calls = 0
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: capture, planItems: [],
            current: { f.current() }, noStopOrdered: true, reviewWithoutPlan: true, complete: { messages in
                calls += 1
                #expect(messages[0].content.contains("Captured review profile: brainstorm"))
                return #"{"score":30,"findings":[],"missing":["Offer distinct options"],"requiresUser":false,"reason":"Synthetic"}"#
            })
        #expect(calls == 1)
        guard case .hostReviewContinuation(let feedback)? = result?.decision else {
            Issue.record("Typed host feedback required, never fake-human continuation")
            return
        }
        #expect(feedback.origin == .automaticAssessment && feedback.receipt == capture.receipt)
        let persisted = try f.db.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.scope.storage,
            includeOrdinaryWireLedger: true)
        #expect(persisted.recordedTurns.isEmpty && persisted.entries.count == 2)
        try f.db.insertMessage(id: "next-human", sessionId: f.owner.sessionID, role: "user", content: "Next task")
        #expect(f.current() == nil)
    }

    @Test("Completed Point review rejects replacement of the physical compiled part even with identical body")
    func replacedCompiledPartIdentity() throws {
        let f = try Fixture(mode: .orchestrator)
        try f.complete()
        let captured = try #require(f.current())
        let connection = try #require(f.db.db)
        let observed = try connection.scalar("SELECT id FROM message_parts WHERE message_id=? COLLATE BINARY AND type='compiled_context'", f.user.id) as? String
        let original = try #require(observed)
        let replacement = "synthetic-replaced-compiled-part"
        try connection.run("UPDATE message_parts SET id=? WHERE id=? COLLATE BINARY", replacement, original)
        #expect(try connection.scalar("SELECT content FROM message_parts WHERE id=? COLLATE BINARY", replacement) as? String == f.expected.compiledContext)
        #expect(f.current() == nil)
        try connection.run("UPDATE message_parts SET id=? WHERE id=? COLLATE BINARY", original, replacement)
        #expect(f.current() == captured)
    }

    @Test("Completed Point review refuses excessive terminal tool bytes instead of treating truncation as evidence")
    func oversizedCompletedEvidence() throws {
        let f = try Fixture(mode: .orchestrator)
        try f.complete()
        let captured = try #require(f.current())
        let connection = try #require(f.db.db)
        try connection.run("UPDATE message_parts SET tool_result=? WHERE message_id='assistant-point' AND type='tool_call'",
            String(repeating: "x", count: 8_388_609))
        #expect(f.current() == nil)
        try connection.run("UPDATE message_parts SET tool_result='verified fixture' WHERE message_id='assistant-point' AND type='tool_call'")
        #expect(f.current() == captured)
    }

    @Test("Changed actual compiler receipt revokes an in-flight typed review even if restored")
    func changedPointReceiptRetiresReview() async throws {
        let f = try Fixture(mode: .orchestrator)
        try f.complete()
        let captured = try #require(f.current())
        var checks = 0, calls = 0
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: captured, planItems: [], current: {
                checks += 1
                if checks == 3 {
                    var changed = f.user
                    changed.parts = [.text(changed.content), .compiledContext("Changed compiler data")]
                    #expect(f.bridge.saveMessageReportingFailure(changed, sessionId: f.owner.sessionID))
                    let denied = f.current()
                    #expect(f.bridge.saveMessageReportingFailure(f.user, sessionId: f.owner.sessionID))
                    return denied
                }
                return f.current()
            }, noStopOrdered: true, reviewWithoutPlan: true, complete: { _ in
                calls += 1
                return #"{"score":30,"findings":[],"missing":["Synthetic finding"],"requiresUser":false,"reason":"Synthetic"}"#
            })
        #expect(calls == 1 && checks == 3 && result == nil)
        #expect(f.current() == captured) // Fresh evidence may agree; the retired review still does not publish.
    }
}


extension TaskGuidancePointQualityReviewTests {
    enum CompletedReviewLimit: String, CaseIterable, Sendable {
        case parts, bytes
    }

    private struct BoundaryFixture {
        let limit: CompletedReviewLimit
        let partID: String
        let nextOrder: Int
        let exactPayload: String
    }

    // Independent Swift byte accounting from actual persisted wire records.
    // Includes identifiers and all nullable textual columns counted by the
    // bounded reader, not just the generated body or Swift character count.
    private func byteCount(_ parts: [MessagePartRecord]) -> Int {
        parts.reduce(0) { partial, part in
            let fields: [String?] = [part.id, part.messageId, part.type, part.content,
                part.toolName, part.toolArgs, part.toolResult, part.toolCallId]
            return partial + fields.reduce(0) { $0 + ($1?.utf8.count ?? 0) }
        }
    }

    private func prepareBoundary(_ f: Fixture, limit: CompletedReviewLimit) throws -> BoundaryFixture {
        let initial = try f.db.readCompletedTaskGuidancePoint(f.stored, expected: f.expected)
        let count = initial.assistantParts.count
        let assistant = f.expected.request.assistantID
        switch limit {
        case .parts:
            try #require(count < 1_024)
            try f.db.inTransaction {
                for index in count..<1_024 {
                    try f.db.insertMessagePart(id: "bounded-part-\(index)", messageId: assistant,
                        type: "reasoning", content: "ไทย synthetic step", sequenceOrder: index)
                }
            }
            return .init(limit: limit, partID: "over-limit-part", nextOrder: 1_024, exactPayload: "")
        case .bytes:
            let id = "bounded-body"
            let prefix = "ไทย🙂 e\u{0301} synthetic evidence "
            let overhead = byteCount(initial.assistantParts) + id.utf8.count + assistant.utf8.count + "reasoning".utf8.count
            let payloadBytes = 8_388_608 - overhead
            try #require(payloadBytes > prefix.utf8.count)
            let payload = prefix + String(repeating: "x", count: payloadBytes - prefix.utf8.count)
            #expect(payload.utf8.count == payloadBytes && payload.count < payloadBytes)
            try f.db.insertMessagePart(id: id, messageId: assistant, type: "reasoning",
                content: payload, sequenceOrder: count)
            return .init(limit: limit, partID: id, nextOrder: count, exactPayload: payload)
        }
    }

    // Write only to the explicitly supplied file-backed synthetic second
    // connection, as a different writer could alter the persisted evidence.
    private func setOverflow(_ overflow: Bool, boundary: BoundaryFixture, assistantID: String,
                             observer: Connection) throws {
        switch boundary.limit {
        case .parts:
            if overflow {
                try observer.run("INSERT INTO message_parts(id,message_id,type,content,sequence_order) VALUES(?,?,?,?,?)",
                    boundary.partID, assistantID, "reasoning", "one extra part", Int64(boundary.nextOrder))
            } else {
                try observer.run("DELETE FROM message_parts WHERE id=? AND message_id=?", boundary.partID, assistantID)
            }
        case .bytes:
            let payload = boundary.exactPayload + (overflow ? "x" : "")
            try observer.run("UPDATE message_parts SET content=? WHERE id=? AND message_id=?",
                payload, boundary.partID, assistantID)
        }
        #expect(observer.changes == 1)
    }

    private func writeStamp(_ f: Fixture) throws -> TaskGuidanceReviewPublicationStamp {
        try f.db.captureTaskGuidanceReviewPublication(scope: f.predecessor, projectRoot: f.owner.storedDirectory)
    }

    private func commit(_ f: Fixture, stamp: TaskGuidanceReviewPublicationStamp,
                        capture: TaskGuidanceQualityReviewCapture, id: String, note: String) throws -> CommittedTaskGuidanceReviewNote {
        try f.bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: f.user.id, humanText: capture.latestHumanPrompt,
            assistantID: f.expected.request.assistantID, answer: capture.answer, noteID: id, note: note)
    }

    private func notes(_ f: Fixture, observer: Connection) throws -> [String] {
        try observer.prepare("SELECT id FROM messages WHERE session_id=? COLLATE BINARY AND role='system' ORDER BY rowid",
            f.owner.sessionID).map { row in try #require(row[0] as? String) }
    }

    @Test("File-backed exact completed Point review accepts the terminal boundary, rejects one extra part/byte and stale note",
          arguments: [ContextMode.pointContext, .orchestrator], CompletedReviewLimit.allCases)
    func exactFileBackedBoundary(mode: ContextMode, limit: CompletedReviewLimit) async throws {
        let scratch = try TestDatabaseScratch.directory("point-review-exact-boundary")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let f = try Fixture(mode: mode, scratch: scratch, withReport: true)
        defer { f.db.disconnectForReset() }
        let observer = try Connection(f.db.dbPath)
        let assistant = f.expected.request.assistantID
        try f.db.insertSession(id: "foreign-chat", projectId: f.owner.storedProjectID,
            title: "Foreign synthetic chat", directory: f.owner.storedDirectory)
        try f.complete()
        let boundary = try prepareBoundary(f, limit: limit)
        let acceptedStored = try f.db.readCompletedTaskGuidancePoint(f.stored, expected: f.expected)
        let acceptedBytes = byteCount(acceptedStored.assistantParts)
        let acceptedCount = acceptedStored.assistantParts.count
        switch limit {
        case .parts:
            #expect(acceptedCount == 1_024 && acceptedBytes < 8_388_608)
        case .bytes:
            #expect(acceptedBytes == 8_388_608 && acceptedCount < 1_024)
        }
        let reports = acceptedStored.assistantParts.filter { $0.type == "context_assembly" }
        try #require(reports.count == 1)
        let reportBody = try #require(reports.first?.content)
        let storedReport = try JSONDecoder().decode(ContextAssemblyReport.self, from: Data(reportBody.utf8))
        #expect(storedReport == (try #require(f.expected.assistantReport)))
        let captured = try #require(f.current())
        #expect(captured.latestHumanPrompt == f.user.content && captured.answer == f.answer)
        #expect(captured.toolEvidence.contains("verified fixture"))
        let foreignBridge = DatabaseBridge(db: f.db, projectHomeDirectory: scratch)
        #expect(f.receipt.completedCapture(bridge: foreignBridge, turn: f.turn, phases: f.phases,
            visibleAnswer: f.answer, planItems: []) == nil)
        let oldStamp = try writeStamp(f)
        #expect(try notes(f, observer: observer).isEmpty)

        // One additional byte or part denies the exact completed owner before
        // any review can call its completion seam or obtain a note write.
        try setOverflow(true, boundary: boundary, assistantID: assistant, observer: observer)
        switch limit {
        case .parts:
            #expect(try observer.scalar("SELECT count(*) FROM message_parts WHERE message_id=?", assistant) as? Int64 == 1_025)
        case .bytes:
            #expect(try observer.scalar("SELECT length(CAST(content AS BLOB)) FROM message_parts WHERE id=? AND message_id=?",
                boundary.partID, assistant) as? Int64 == Int64(boundary.exactPayload.utf8.count + 1))
            #expect(acceptedBytes + 1 == 8_388_609)
        }
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            _ = try f.db.readCompletedTaskGuidancePoint(f.stored, expected: f.expected)
        }
        #expect(f.current() == nil)
        var deniedCalls = 0
        let denied = await AnswerQualityGateRunner.evaluateCaptured(capture: captured, planItems: [],
            current: { f.current() }, noStopOrdered: true, reviewWithoutPlan: true, complete: { _ in
                deniedCalls += 1
                return #"{"score":95,"findings":[],"missing":[],"requiresUser":false,"reason":"Synthetic"}"#
            })
        #expect(denied == nil && deniedCalls == 0)
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try commit(f, stamp: oldStamp, capture: captured, id: "oversized-note", note: "Must not publish")
        }
        #expect(try notes(f, observer: observer).isEmpty)

        // Restoring identical material allows a new review, never an old
        // epoch's write. The synthetic completion only sees true evidence.
        try setOverflow(false, boundary: boundary, assistantID: assistant, observer: observer)
        #expect(f.current() == captured)
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try commit(f, stamp: oldStamp, capture: captured, id: "restored-stale-note", note: "Must not publish")
        }
        #expect(try notes(f, observer: observer).isEmpty)
        var acceptedCalls = 0
        let evaluated = await AnswerQualityGateRunner.evaluateCaptured(capture: captured, planItems: [],
            current: { f.current() }, noStopOrdered: true, reviewWithoutPlan: true, complete: { messages in
                acceptedCalls += 1
                #expect(messages[0].content.contains("Captured review profile: brainstorm"))
                return #"{"score":95,"findings":[],"missing":[],"requiresUser":false,"reason":"Synthetic"}"#
            })
        let outcome = try #require(evaluated)
        let verdict = try #require(outcome.verdict)
        #expect(acceptedCalls == 1)
        let before = try writeStamp(f)
        try #require(f.current() == captured)
        let after = try writeStamp(f)
        try #require(before == after)
        let noteBody = AnswerQualityGate.note(for: verdict, decision: outcome.decision)
        let committed = try commit(f, stamp: before, capture: captured, id: "accepted-note", note: noteBody)
        #expect(try f.db.isCommittedTaskGuidanceReviewNoteCurrent(committed, body: noteBody))
        #expect(try notes(f, observer: observer) == ["accepted-note"])
        // The successor cannot turn the previous reviewed pair into a fresh
        // authorization. The exactly one accepted note remains the only one.
        try f.db.insertMessage(id: "next-human", sessionId: f.owner.sessionID, role: "user", content: "New task")
        #expect(f.current() == nil)
        #expect(try !f.db.isCommittedTaskGuidanceReviewNoteCurrent(committed, body: noteBody))
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try commit(f, stamp: before, capture: captured, id: "superseded-note", note: "Must not publish")
        }
        #expect(try notes(f, observer: observer) == ["accepted-note"])
        #expect(try observer.scalar("SELECT count(*) FROM messages WHERE session_id='foreign-chat'") as? Int64 == 0)
    }
}
