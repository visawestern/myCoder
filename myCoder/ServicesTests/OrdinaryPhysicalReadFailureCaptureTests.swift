import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Real local failure evidence and H02/H05 persistence, not a provider or user database.
@MainActor
@Suite("Typed local failure survives the actual ordinary capture and SQLite reopen")
struct OrdinaryPhysicalReadFailureCaptureTests {
    private actor FixtureTransport: ChatTransport {
        var rounds: [[TransportEvent]]
        private(set) var requestCount = 0
        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requestCount += 1
            guard !rounds.isEmpty else { throw FixtureError.exhausted }
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }
    private enum FixtureError: Error { case exhausted }
    private final class Presenter: TurnApprovalPresenter {
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {}
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    private func scriptedRound(_ id: String, _ tool: String, _ args: [String: String],
                               native: Bool) -> [TransportEvent] {
        if native {
            return [.toolCall(.init(id: id, name: tool, arguments: NativeToolCall.jsonArguments(args))),
                    .finish(reason: "tool_calls")]
        }
        let argumentText = args.keys.sorted().map { "\($0)=\(args[$0]!)" }.joined(separator: " ")
        let text = "<" + tool + ">" + argumentText + "</" + tool + ">"
        let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: "stop")
        #expect(calls.count == 1)
        #expect(calls.first?.emulatedArguments() == args)
        return [.text(text)] + calls.map(TransportEvent.toolCall) + [.finish(reason: "stop")]
    }

    @Test("Actual missing file/directory and invalid window retain failure, never success; exact history survives reopening",
          arguments: [true, false])
    func actualFailureThroughStorage(native: Bool) async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("mycoder-ordinary-failure-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        try fm.createDirectory(at: project.appendingPathComponent("empty"), withIntermediateDirectories: false)
        let literal = "error: literal synthetic file text\nsecond line\n"
        try Data(literal.utf8).write(to: project.appendingPathComponent("fixture.txt"))
        let sqlite = root.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: sqlite)
        defer { db.disconnectForReset() }
        let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: project.path,
                                              storedDirectory: project.path)
        try db.insertProject(id: project.path, name: "Synthetic", path: project.path)
        try db.insertSession(id: owner.sessionID, projectId: project.path, title: "Synthetic", directory: project.path)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
        let phases = TurnPhaseCenter()
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
        store.currentSessionID = owner.sessionID
        let rawUser = "Synthetic read failure fixture"
        store.append(.init(id: "fixture-u", role: .user, content: rawUser, isFinished: true), to: owner.sessionID)
        let turn = phases.begin(sessionID: owner.sessionID, assistantID: "fixture-a")
        store.append(.init(id: "fixture-a", role: .assistant, content: "", isStreaming: true), to: owner.sessionID)
        let prepared = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: "fixture-u", directory: owner.storedDirectory, rawAuthoredText: rawUser, knownNotices: []),
            turn: turn, modelText: rawUser, directParts: [], system: "Synthetic fixture",
            dialect: native ? .native : .text, bridge: bridge, store: store, phases: phases)
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }

        let rounds = [
            scriptedRound("missing-dir", "list_dir", ["path": "missing-dir"], native: native),
            scriptedRound("missing-file", "read_file", ["path": "missing.txt"], native: native),
            scriptedRound("invalid-window", "read_file", ["path": "fixture.txt", "offset": "4", "limit": "1"], native: native),
            scriptedRound("literal", "read_file", ["path": "fixture.txt"], native: native),
            scriptedRound("empty", "list_dir", ["path": "empty"], native: native),
            scriptedRound("cached", "list_dir", ["path": "empty"], native: native),
            [.text("Final synthetic reply."), .finish(reason: "stop")]
        ]
        let executor = ProjectWebToolExecutor(projectRoot: project.path, accessLevel: .askBeforeChanges,
            homeDirectory: root, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: Presenter(),
            assistantID: "fixture-a", sessionID: owner.sessionID, projectRoot: project.path,
            agentMode: .build, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
        let schemas: [ToolSchema]? = native ? [
            .init(name: "list_dir", description: "Synthetic", parameters: ["type": "object"]),
            .init(name: "read_file", description: "Synthetic", parameters: ["type": "object"])
        ] : nil
        let completion = try await DirectTurnService.run(messages: prepared.messages, model: "fixture", nativeTools: schemas,
            transport: FixtureTransport(rounds), tools: runtime, sessionID: owner.sessionID, phases: phases, turn: turn,
            historyCapture: prepared.capture) { event in
                await MainActor.run {
                    if case .finished = event { return }
                    guard phases.receive(event, for: turn) else { return }
                    switch event {
                    case .toolStarted(let name, let arguments, let callID):
                        let args = TurnArtifactsLogic.timelineArguments(tool: name, arguments: arguments, projectRoot: project.path)
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) {
                            $0.parts.append(.toolCall(name: name, args: args, result: nil, callID: callID))
                        }
                    case .toolFinished(_, let callID, let result):
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                            row.parts = row.parts.map { part in
                                guard case .toolCall(let name, let args, _, let id) = part, id == callID else { return part }
                                return .toolCall(name: name, args: args, result: result, callID: id)
                            }
                        }
                    case .text(let text):
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) { $0.content = text }
                    default: break
                    }
                }
            }
        #expect(completion == .finalAnswer)
        #expect(store.deliverTerminalAssistantReply(for: turn, phases: phases, ordinaryTerminal: .completed,
            finish: { phases.move(to: .finished, for: $0) }, fill: { $0.content = "Final synthetic reply." }))
        let first = try bridge.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
                                                        includeOrdinaryWireLedger: true)
        let captured = try #require(first.recordedTurns.first?.turn)
        #expect(first.recordedTurns.count == 1 && first.rejectedRecordedTurns.isEmpty)
        try assertEvidence(captured, native: native)
        store.unbindOrdinaryWirePresentation(prepared.binding)
        db.disconnectForReset()

        let reopened = DatabaseManager(preparingAt: sqlite)
        defer { reopened.disconnectForReset() }
        let reopenedBridge = DatabaseBridge(db: reopened, projectHomeDirectory: project)
        let generation = try #require(reopened.startupReadReceipt)
        let scope = try reopened.readOrdinaryHistoryScope(sessionID: owner.sessionID, expectedDirectory: project.path,
                                                         expectedGeneration: generation)
        let restored = try reopenedBridge.readOrdinaryStoredHistory(owner: owner, expectedStorage: scope.storage,
                                                                    includeOrdinaryWireLedger: true)
        let restoredTurn = try #require(restored.recordedTurns.first?.turn)
        try assertEvidence(restoredTurn, native: native)
        let providerJSON = String(decoding: try JSONEncoder().encode(restoredTurn.providerArchiveView()), as: UTF8.self)
        #expect(!providerJSON.contains("physicalReadFailure"))
        #expect(providerJSON.contains("offset 4 is beyond the end"))
    }

    private func assertEvidence(_ turn: OrdinaryWireHistory.Turn, native: Bool) throws {
        #expect(turn.state == .completed)
        var kinds: [OrdinaryWireHistory.ResultKind] = []
        var facts: [OrdinaryPhysicalReadFailureFact?] = []
        var successful: [Bool] = []
        for row in turn.events {
            if case .native(let batch) = row.event {
                #expect(native)
                for result in batch.results {
                    kinds.append(result.kind); facts.append(result.physicalReadFailure?.fact)
                    successful.append(result.physicalRead != nil)
                    if let failure = result.physicalReadFailure {
                        let call = try #require(batch.calls.first { $0.id == result.callID })
                        #expect(failure.matches(call: call.nativeCall, returnedText: result.wireText))
                    }
                }
            }
            if case .emulated(let batch) = row.event {
                #expect(!native)
                for result in batch.observations {
                    kinds.append(try #require(result.resultKind)); facts.append(result.physicalReadFailure?.fact)
                    successful.append(result.physicalRead != nil)
                    if let failure = result.physicalReadFailure {
                        let name = try #require(result.name), args = try #require(result.recordedArguments)
                        #expect(failure.matches(call: .init(name: name, arguments: args, argumentSource: .emulated),
                                                returnedText: result.recordedResult))
                    }
                }
            }
        }
        #expect(kinds == [.observed, .observed, .observed, .observed, .observed, .cachedReplay])
        #expect(facts == [.pathMissing, .pathMissing, .requestedWindowOutsideFile, nil, nil, nil])
        #expect(successful == [false, false, false, true, true, false])
    }

    private final class CountedMissingDirectory: FileManager, @unchecked Sendable {
        let paths = Mutex<[String]>([])
        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            paths.withLock { $0.append(path) }
            return try super.contentsOfDirectory(atPath: path)
        }
    }

    @Test("Actual missing-directory failure commits before Stop; reopen retains it without second POST",
          arguments: [true, false])
    func stoppedAfterCommittedFailure(native: Bool) async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("mycoder-failure-stop-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("project", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        let sqlite = root.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: sqlite)
        defer { db.disconnectForReset() }
        let owner = OrdinaryStoredHistoryOwner(sessionID: "stop-chat", storedProjectID: project.path,
                                               storedDirectory: project.path)
        try db.insertProject(id: project.path, name: "Synthetic", path: project.path)
        try db.insertSession(id: owner.sessionID, projectId: project.path, title: "Synthetic", directory: project.path)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
        let phases = TurnPhaseCenter()
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
        store.currentSessionID = owner.sessionID
        let text = "Synthetic missing directory"
        store.append(.init(id: "stop-u", role: .user, content: text), to: owner.sessionID)
        let turn = phases.begin(sessionID: owner.sessionID, assistantID: "stop-a")
        store.append(.init(id: "stop-a", role: .assistant, content: "", isStreaming: true), to: owner.sessionID)
        let prepared = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: "stop-u", directory: owner.storedDirectory, rawAuthoredText: text, knownNotices: []),
            turn: turn, modelText: text, directParts: [], system: "Synthetic fixture",
            dialect: native ? .native : .text, bridge: bridge, store: store, phases: phases)
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }
        // Exactly one local directory attempt; the next provider round is forbidden.
        let transport = FixtureTransport([scriptedRound("stop-read", "list_dir", ["path": "missing-stop"], native: native)])
        let counted = CountedMissingDirectory()
        let executor = ProjectWebToolExecutor(projectRoot: project.path, fileManager: counted,
            accessLevel: .askBeforeChanges, homeDirectory: root, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: Presenter(),
            assistantID: "stop-a", sessionID: owner.sessionID, projectRoot: project.path,
            agentMode: .build, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
        let schemas: [ToolSchema]? = native ? [
            .init(name: "list_dir", description: "Synthetic", parameters: ["type": "object"])
        ] : nil
        let beforeStop = Mutex<OrdinaryPhysicalReadFailureReceipt?>(nil)
        let pending = Task {
            try await DirectTurnService.run(messages: prepared.messages, model: "fixture", nativeTools: schemas,
                transport: transport, tools: runtime, sessionID: owner.sessionID, phases: phases, turn: turn,
                historyCapture: prepared.capture) { event in
                    let stopNow = await MainActor.run { () -> Bool in
                        if case .finished = event { return false }
                        guard phases.receive(event, for: turn) else { return false }
                        switch event {
                        case .toolStarted(let name, let arguments, let callID):
                            let args = TurnArtifactsLogic.timelineArguments(tool: name, arguments: arguments, projectRoot: project.path)
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) {
                                $0.parts.append(.toolCall(name: name, args: args, result: nil, callID: callID))
                            }
                        case .toolFinished(_, let callID, let result):
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                                row.parts = row.parts.map { part in
                                    guard case .toolCall(let name, let args, _, let id) = part, id == callID else { return part }
                                    return .toolCall(name: name, args: args, result: result, callID: id)
                                }
                            }
                            // For read-only calls, TurnEngine checkpoints the result BEFORE
                            // this event and has not yet appended its batch for a new POST.
                            do {
                                let snapshot = try bridge.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
                                    includeOrdinaryWireLedger: true)
                                let entry = try #require(snapshot.recordedTurns.first)
                                #expect(entry.turn.state == .inFlight)
                                let receipt = try Self.singleUnsentFailure(entry.turn, native: native)
                                beforeStop.withLock { $0 = receipt }
                            } catch {
                                Issue.record("Expected already committed failed-read receipt before Stop: \(error)")
                            }
                            _ = store.stopAssistantReply(for: turn, phases: phases, streamingText: "",
                                placeholder: "STOPPED_AFTER_FAILURE", finish: { phases.move(to: .cancelled, for: $0) })
                            #expect(phases.phase(for: owner.sessionID) == .cancelled)
                            return true
                        default: break
                        }
                        return false
                    }
                    if stopNow { withUnsafeCurrentTask { $0?.cancel() } }
                }
        }
        defer { pending.cancel() }
        do {
            _ = try await pending.value
            Issue.record("A stopped failed-read round cannot finish normally")
        } catch is CancellationError { }
        catch { Issue.record("Expected cancellation after failed-read receipt: \(error)") }
        let discovered = try #require(beforeStop.withLock { $0 })
        #expect(await transport.requestCount == 1)
        #expect(counted.paths.withLock { $0 } == [project.appendingPathComponent("missing-stop").path])
        let stopped = try bridge.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
            includeOrdinaryWireLedger: true)
        let ledger = try #require(stopped.recordedTurns.first)
        #expect(stopped.recordedTurns.count == 1 && stopped.rejectedRecordedTurns.isEmpty)
        #expect(ledger.turn.state == .interrupted)
        #expect(try Self.singleUnsentFailure(ledger.turn, native: native) == discovered)
        store.unbindOrdinaryWirePresentation(prepared.binding)
        db.disconnectForReset()

        let reopened = DatabaseManager(preparingAt: sqlite)
        defer { reopened.disconnectForReset() }
        let generation = try #require(reopened.startupReadReceipt)
        let scope = try reopened.readOrdinaryHistoryScope(sessionID: owner.sessionID, expectedDirectory: project.path,
                                                         expectedGeneration: generation)
        let restored = try reopened.readOrdinaryStoredHistory(owner: owner, expectedStorage: scope.storage,
            includeOrdinaryWireLedger: true)
        let durable = try #require(restored.recordedTurns.first)
        #expect(restored.recordedTurns.count == 1 && restored.rejectedRecordedTurns.isEmpty)
        #expect(durable.turn.owner.attemptID == ledger.turn.owner.attemptID)
        #expect(durable.turn.state == .interrupted && durable.revision == ledger.revision)
        #expect(try Self.singleUnsentFailure(durable.turn, native: native) == discovered)
        let archive = String(decoding: try JSONEncoder().encode(durable.turn.providerArchiveView()), as: UTF8.self)
        #expect(!archive.contains("physicalReadFailure"))
        #expect(archive.contains("error: cannot list missing-stop"))
        #expect(await transport.requestCount == 1)
        #expect(counted.paths.withLock { $0 }.count == 1)
    }

    private nonisolated static func singleUnsentFailure(_ turn: OrdinaryWireHistory.Turn, native: Bool) throws
        -> OrdinaryPhysicalReadFailureReceipt {
        #expect(turn.events.count == 2)
        let item = try #require(turn.events.last)
        if native {
            guard case .native(let batch) = item.event else { throw FixtureError.exhausted }
            #expect(!batch.wireWasAppended && batch.calls.count == 1 && batch.results.count == 1)
            let call = try #require(batch.calls.first)
            let result = try #require(batch.results.first)
            #expect(result.kind == .observed && result.physicalRead == nil)
            #expect(result.wireText == "error: cannot list missing-stop")
            let failure = try #require(result.physicalReadFailure)
            #expect(failure.fact == .pathMissing && failure.matches(call: call.nativeCall, returnedText: result.wireText))
            return failure
        }
        guard case .emulated(let batch) = item.event else { throw FixtureError.exhausted }
        #expect(batch.postedFeedback == nil && batch.observations.count == 1)
        let result = try #require(batch.observations.first)
        #expect(result.resultKind == .observed && result.physicalRead == nil)
        #expect(result.recordedResult == "error: cannot list missing-stop")
        let failure = try #require(result.physicalReadFailure)
        let name = try #require(result.name)
        let arguments = try #require(result.recordedArguments)
        #expect(failure.fact == .pathMissing && failure.matches(call: .init(
            name: name, arguments: arguments, argumentSource: .emulated), returnedText: result.recordedResult))
        return failure
    }

    @Test("Mixed, cached and blocked observation inputs cannot create physical result credentials")
    func conflictingAndReplayedObservationInputs() throws {
        let args = ["path": "fixture.txt"]
        let body = "fixture"
        let success = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .readFile,
            normalizedArguments: args, returnedText: body))
        let failure = try #require(OrdinaryPhysicalLocalReadFailureObservation.failedIO(tool: .readFile,
            normalizedArguments: args, error: CocoaError(.fileReadNoSuchFile), returnedText: body))
        let mixed = TurnToolExecution(text: body, physicalReadObservation: success, physicalReadFailureObservation: failure)
        #expect(mixed.physicalReadObservation == nil && mixed.physicalReadFailureObservation == nil)
        let cached = TurnToolExecution(text: body, cachedReplay: true, physicalReadFailureObservation: failure)
        #expect(cached.physicalReadFailureObservation == nil)
        let blocked = TurnToolExecution(text: body, repeatBlocked: true, physicalReadFailureObservation: failure)
        #expect(blocked.physicalReadFailureObservation == nil)
    }
}
