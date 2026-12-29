import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

private typealias History = OrdinaryWireHistory

@Suite("Ordinary wire capture at actual engine boundaries")
struct OrdinaryWireTurnCaptureTests {
    private enum FixtureError: Error, Equatable { case checkpointRejected, streamInterrupted }

    private actor ReceiptStore {
        private(set) var snapshots: [History.Turn] = []
        private(set) var revisions: [Int] = []
        let rejectObserved: Bool
        let rejectTerminal: Bool
        let cancelAfterAssistant: Bool
        init(rejectObserved: Bool = false, rejectTerminal: Bool = false, cancelAfterAssistant: Bool = false) {
            self.rejectObserved = rejectObserved
            self.rejectTerminal = rejectTerminal
            self.cancelAfterAssistant = cancelAfterAssistant
        }
        func append(_ receipt: OrdinaryWireTurnCapture.Checkpoint) throws {
            let snapshot = receipt.turn
            #expect(receipt.previousRevision == revisions.last)
            #expect(receipt.revision == (revisions.last ?? -1) + 1)
            if rejectTerminal, snapshot.state != .inFlight { throw FixtureError.checkpointRejected }
            if rejectObserved, snapshot.state == .inFlight, snapshot.events.contains(where: { stamped in
                if case .native(let batch) = stamped.event { return !batch.results.isEmpty }
                return false
            }) { throw FixtureError.checkpointRejected }
            snapshots.append(snapshot)
            revisions.append(receipt.revision)
            if cancelAfterAssistant, snapshot.state == .inFlight, let last = snapshot.events.last,
               case .assistant = last.event { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }

    private final class ScriptTransport: ChatTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let script: [[TransportEvent]]
        private var recorded: [TurnRequest] = []
        private let terminalError: FixtureError?
        init(_ script: [[TransportEvent]], terminalError: FixtureError? = nil) {
            self.script = script
            self.terminalError = terminalError
        }

        var requests: [TurnRequest] { lock.lock(); defer { lock.unlock() }; return recorded }

        private func take(_ request: TurnRequest) -> [TransportEvent] {
            lock.lock(); defer { lock.unlock() }
            let i = recorded.count
            recorded.append(request)
            return script[min(i, script.count - 1)]
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let events = take(request)
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                if let terminalError { continuation.finish(throwing: terminalError) }
                else { continuation.finish() }
            }
        }
    }

    private final class Executor: TurnToolExecuting, @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        let outcomes: [String: TurnToolExecution]
        let parallel: Bool
        let cancelOnReturn: Bool
        let cancelOnProvenance: Bool

        init(_ outcomes: [String: TurnToolExecution], parallel: Bool = false, cancelOnReturn: Bool = false,
             cancelOnProvenance: Bool = false) {
            self.outcomes = outcomes
            self.parallel = parallel
            self.cancelOnReturn = cancelOnReturn
            self.cancelOnProvenance = cancelOnProvenance
        }

        var executedNames: [String] { lock.lock(); defer { lock.unlock() }; return names }
        private func record(_ name: String) { lock.lock(); names.append(name); lock.unlock() }

        func canRunInParallel(_ call: WebToolCall) async -> Bool { parallel }
        func executeOutcome(_ call: WebToolCall) async -> TurnToolExecution {
            record(call.name)
            if cancelOnReturn { withUnsafeCurrentTask { $0?.cancel() } }
            return outcomes[call.name] ?? .init(text: "unexpected")
        }
        func execute(_ call: WebToolCall) async -> String { await executeOutcome(call).text }
        func externalSource(of call: WebToolCall) async -> String? {
            guard cancelOnProvenance else { return nil }
            withUnsafeCurrentTask { $0?.cancel() }
            return "fixture external source"
        }
    }

    private struct Gate: TurnApprovalGate {
        let deny: String?
        init(deny: String? = nil) { self.deny = deny }
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            tool == deny ? .deny(reason: "fixture denial") : .allow
        }
    }

    private let user = History.CurrentUser(sessionID: "s", rowID: "u", content: .init("ask"))

    private func capture(_ log: ReceiptStore) -> OrdinaryWireTurnCapture {
        .init(owner: .init(sessionID: user.sessionID, userID: user.rowID, assistantID: "a", attemptID: UUID()),
              currentUser: user, checkpoint: { try await log.append($0) })
    }

    private func request(_ style: TurnToolMessageStyle = .native, text: String = "ask") -> TurnRequest {
        .init(messages: [.init(role: "system", content: "harness"), .init(role: "user", content: text)],
              model: "fixture", toolMessageStyle: style)
    }

    private func replay(_ row: History.Turn, dialect: History.Dialect = .native) throws -> [DirectChatMessage] {
        try History.project([.recorded(row)],
            currentUser: .init(sessionID: "s", rowID: "next", content: .init("next")),
            systemPrompt: "harness", dialect: dialect).map(\.message)
    }

    private func expectSameWire(_ actual: [DirectChatMessage], _ reconstructed: [DirectChatMessage]) {
        #expect(actual.count == reconstructed.count)
        for (a, b) in zip(actual, reconstructed) {
            #expect(a.role == b.role)
            #expect(Data(a.content.utf8) == Data(b.content.utf8))
            #expect(a.serializedContent() == b.serializedContent())
            #expect(a.toolCallID.map { Data($0.utf8) } == b.toolCallID.map { Data($0.utf8) })
            let left = a.toolCalls ?? []
            let right = b.toolCalls ?? []
            #expect(left.count == right.count)
            for (x, y) in zip(left, right) {
                #expect(Data(x.id.utf8) == Data(y.id.utf8))
                #expect(Data(x.name.utf8) == Data(y.name.utf8))
                #expect(Data(x.arguments.utf8) == Data(y.arguments.utf8))
                #expect(x.argumentSource == y.argumentSource)
            }
        }
    }

    @Test func nativeResultsAndDenialPersistInActualWireOrderWithOneBoundID() async throws {
        let raw = #" { "path" : "é", "extra": [false, null, {"n":2}] } "#
        let calls = [NativeToolCall(id: "", name: "read_file", arguments: raw),
                     .init(id: "denied", name: "grep", arguments: "{}"),
                     .init(id: "cached", name: "list_dir", arguments: "{}")]
        let transport = ScriptTransport([
            [.text("working")] + calls.map(TransportEvent.toolCall) + [.finish(reason: "tool_calls")],
            [.text("d"), .text("done"), .finish(reason: "stop")]
        ])
        let log = ReceiptStore()
        let engine = TurnEngine(transport: transport, executor: Executor(
            ["read_file": .init(text: "value"), "list_dir": .init(text: "", cachedReplay: true)],
            parallel: true), approvals: Gate(deny: "grep"))
        let result = try await engine.run(request(), historyCapture: capture(log)) { _ in }
        #expect(result == .finalAnswer)
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .completed)
        #expect(saved.events.count == 3)
        guard case .native(let batch) = saved.events[1].event else { Issue.record("Missing native batch"); return }
        #expect(batch.wireWasAppended)
        #expect(batch.calls.count == 3)
        #expect(!batch.calls[0].id.isEmpty)
        #expect(batch.results.map(\.callID) == batch.calls.map(\.id))
        #expect(batch.results.map(\.kind) == [.observed, .denied, .cachedReplay])
        #expect(batch.results.map(\.wireText) == ["value", "fixture denial", ""])
        #expect(Data(batch.calls[0].arguments.utf8) == Data(raw.utf8))
        let requests = transport.requests
        #expect(requests.count == 2)
        expectSameWire(requests[1].messages, Array(try replay(saved).dropLast(2)))
    }

    @Test func textFeedbackAndBackgroundAreCapturedWhereActuallyAppended() async throws {
        let call = NativeToolCall(id: "e", name: "read_file", arguments: #"{"path":"x"}"#,
                                  argumentSource: .emulated)
        let transport = ScriptTransport([
            [.text("text call"), .toolCall(call), .finish(reason: "tool_calls")],
            [.text("finished"), .finish(reason: "stop")]
        ])
        let log = ReceiptStore()
        let executor = Executor(["read_file": .init(text: "tool result\nquoted")])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        _ = try await engine.run(request(.text), beforeIteration: {
            .init(messages: [.init(role: "user", content: "host background fixture")])
        }, historyCapture: capture(log)) { _ in }
        let saved = try #require(await log.snapshots.last)
        #expect(saved.events.count == 4)
        guard case .emulated(let batch) = saved.events[1].event else { Issue.record("Missing text batch"); return }
        #expect(batch.observations.first?.recordedResult == "tool result\nquoted")
        #expect(batch.observations.first?.resultKind == .observed)
        #expect(batch.postedFeedback != nil)
        guard case .host(let note) = saved.events[2].event else { Issue.record("Missing host frame"); return }
        #expect(note.kind == .backgroundResult)
        #expect(note.content == "host background fixture")
        expectSameWire(transport.requests[1].messages, Array(try replay(saved, dialect: .text).dropLast(2)))
        #expect(executor.executedNames == ["read_file"])
    }

    @Test func cancellationAfterExecutorResultDoesNotForgeAnAppendedBatchOrRepeatAction() async throws {
        let transport = ScriptTransport([[.toolCall(.init(id: "c", name: "read_file", arguments: "{}")),
                                          .finish(reason: "tool_calls")]])
        let log = ReceiptStore()
        let executor = Executor(["read_file": .init(text: "known prior to Stop")], cancelOnReturn: true)
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        let history = capture(log)
        let start = request()
        let task = Task {
            try await engine.run(start, historyCapture: history) { _ in }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(transport.requests.count == 1)
        #expect(executor.executedNames == ["read_file"])
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .interrupted)
        guard case .native(let pending) = saved.events[1].event else { Issue.record("Missing pending batch"); return }
        #expect(!pending.wireWasAppended)
        #expect(pending.results.first?.wireText == "known prior to Stop")
        let projected = try replay(saved)
        #expect(projected.allSatisfy { $0.role != "tool" && $0.toolCalls == nil })
    }

    @Test func duplicateAndForeignCurrentInputsFailBeforeAnyAction() async throws {
        let duplicate = NativeToolCall(id: "dup", name: "read_file", arguments: "{}")
        let transport = ScriptTransport([[.toolCall(duplicate), .toolCall(duplicate), .finish(reason: "tool_calls")]])
        let log = ReceiptStore()
        let executor = Executor([:])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        await #expect(throws: OrdinaryWireTurnCapture.CaptureError.invalidCurrentUser) {
            try await engine.run(request(text: "different current message"), historyCapture: capture(log)) { _ in }
        }
        #expect(transport.requests.isEmpty)
        await #expect(throws: OrdinaryWireTurnCapture.CaptureError.duplicateCall) {
            try await engine.run(request(), historyCapture: capture(log)) { _ in }
        }
        #expect(transport.requests.count == 1)
        #expect(executor.executedNames.isEmpty)
    }

    @Test func checkpointRefusalStopsBeforeAnotherPostWithoutRetryingTool() async throws {
        let log = ReceiptStore(rejectObserved: true)
        let transport = ScriptTransport([[.toolCall(.init(id: "i", name: "read_file", arguments: "{}")),
                                          .finish(reason: "tool_calls")]])
        let executor = Executor(["read_file": .init(text: "one effect")])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        await #expect(throws: FixtureError.checkpointRejected) {
            try await engine.run(request(), historyCapture: capture(log)) { _ in }
        }
        #expect(transport.requests.count == 1)
        #expect(executor.executedNames == ["read_file"])
        let saved = try #require(await log.snapshots.last)
        // No second checkpoint after a failed or ambiguous commit. The
        // prior durable pending call remains unknown, never reported executed.
        #expect(saved.state == .inFlight)
        guard case .native(let pending) = saved.events[1].event else { Issue.record("Missing pending call"); return }
        #expect(pending.results.isEmpty)
        #expect(!pending.wireWasAppended)
        #expect(await log.revisions == [0, 1])
    }

    @Test func failedTerminalCheckpointNeverPresentsFinishedEvent() async throws {
        actor Presentation {
            private(set) var terminals = 0
            func event(_ event: TurnEvent) {
                if case .finished = event { terminals += 1 }
            }
        }
        let presenter = Presentation()
        let log = ReceiptStore(rejectTerminal: true)
        let transport = ScriptTransport([[.text("answer"), .finish(reason: "stop")]])
        let engine = TurnEngine(transport: transport, executor: Executor([:]), approvals: Gate())
        await #expect(throws: FixtureError.checkpointRejected) {
            try await engine.run(request(), historyCapture: capture(log)) { await presenter.event($0) }
        }
        #expect(await presenter.terminals == 0)
        #expect(transport.requests.count == 1)
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .inFlight)
        #expect(saved.events.count == 2)
    }

    @Test func streamTailRetainsPartialProseButNeverReplaysUnverifiedCall() async throws {
        let transport = ScriptTransport([[.text("before"), .text("before Stop"),
                                          .toolCall(.init(id: "unverified", name: "read_file", arguments: "{}"))]],
                                        terminalError: .streamInterrupted)
        let log = ReceiptStore()
        let executor = Executor([:])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        await #expect(throws: FixtureError.streamInterrupted) {
            try await engine.run(request(), historyCapture: capture(log)) { _ in }
        }
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .failed)
        #expect(saved.events.count == 2)
        guard case .assistant(let partial) = saved.events[1].event else { Issue.record("Missing partial prose"); return }
        #expect(partial.text == "before Stop")
        #expect(executor.executedNames.isEmpty)
        #expect(transport.requests.count == 1)
        #expect(try replay(saved).allSatisfy { $0.messageIsNotNative })
    }

    struct CancellingRepairer: TurnToolCallRepairing {
        enum Point: Sendable, Equatable { case observedSource, repair }
        let point: Point
        func observedResponse(from source: ToolCallRepairSource) async {
            if point == .observedSource { withUnsafeCurrentTask { $0?.cancel() } }
        }
        func repair(response: String, finishReason: String?,
                    conversation: [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool) {
            if point == .repair { withUnsafeCurrentTask { $0?.cancel() } }
            // A late repair result must not become an admitted physical call.
            return ([WebToolCall(name: "read_file", arguments: ["path": "synthetic"])], false)
        }
    }

    @Test("Stop during response origin or repair awaits retains the one collected answer, with no call or new request",
          arguments: [CancellingRepairer.Point.observedSource, .repair])
    func stopsAfterStreamBeforeRepair(point: CancellingRepairer.Point) async throws {
        let log = ReceiptStore()
        let transport = ScriptTransport([[.text("observed first"), .text("observed final"),
            .repairResponseOrigin(.init(providerID: "p", modelID: "m")), .finish(reason: "stop")]])
        let executor = Executor([:])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate(),
                                repairer: CancellingRepairer(point: point))
        let history = capture(log)
        let start = request(.text)
        let task = Task { try await engine.run(start, historyCapture: history) { _ in } }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(transport.requests.count == 1 && executor.executedNames.isEmpty)
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .interrupted && saved.events.count == 2)
        guard case .assistant(let assistant) = saved.events[1].event else {
            Issue.record("Collected assistant prose was lost")
            return
        }
        #expect(assistant.text == "observed final")
        #expect(try replay(saved).allSatisfy { $0.messageIsNotNative })
        #expect(await log.revisions == [0, 1, 2])
    }

    @Test("Stop during the final assistant checkpoint cannot append a new host correction or claim completed state",
          arguments: ["stop", "length"])
    func cancelledAtAssistantCheckpoint(finish: String) async throws {
        let log = ReceiptStore(cancelAfterAssistant: true)
        let transport = ScriptTransport([[.text("actually received prose"), .finish(reason: finish)]])
        let executor = Executor([:])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        let history = capture(log)
        let start = request()
        let task = Task { try await engine.run(start, historyCapture: history) { _ in } }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(transport.requests.count == 1 && executor.executedNames.isEmpty)
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .interrupted && saved.events.count == 2)
        guard case .assistant(let assistant) = saved.events[1].event else {
            Issue.record("Expected just the observed prose")
            return
        }
        #expect(assistant.text == "actually received prose")
        #expect(await log.revisions == [0, 1, 2])
    }

    @Test("Stop during provenance after a real tool result preserves that exact receipt, but emits no late source/wire")
    func stoppedDuringProvenance() async throws {
        actor Presentation {
            private(set) var externalSources = 0
            private(set) var terminals = 0
            func event(_ event: TurnEvent) {
                if case .externalSourceRead = event { externalSources += 1 }
                if case .finished = event { terminals += 1 }
            }
        }
        let presenter = Presentation()
        let log = ReceiptStore()
        let transport = ScriptTransport([[.toolCall(.init(id: "c", name: "read_file", arguments: "{}")),
                                          .finish(reason: "tool_calls")]])
        let executor = Executor(["read_file": .init(text: "actual result")], cancelOnProvenance: true)
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        let history = capture(log)
        let start = request()
        let task = Task {
            try await engine.run(start, historyCapture: history) { await presenter.event($0) }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await presenter.externalSources == 0)
        #expect(await presenter.terminals == 0)
        #expect(transport.requests.count == 1 && executor.executedNames == ["read_file"])
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .interrupted)
        guard case .native(let pending) = saved.events[1].event else {
            Issue.record("Missing the admitted tool's observed result")
            return
        }
        #expect(!pending.wireWasAppended && pending.results.count == 1)
        #expect(pending.results.first?.kind == .observed && pending.results.first?.wireText == "actual result")
        #expect(try replay(saved).allSatisfy { $0.messageIsNotNative })
    }

    @Test("Only explicit typed no-dispatch dispositions determine cancellation and denial; tool text is never parsed")
    func typedNonDispatchOutcomes() async throws {
        let log = ReceiptStore()
        let transport = ScriptTransport([
            [.toolCall(.init(id: "d", name: "grep", arguments: "{}")),
             .toolCall(.init(id: "o", name: "glob", arguments: "{}")),
             .finish(reason: "tool_calls")],
            [.text("done"), .finish(reason: "stop")]
        ])
        let sameText = "not executed: synthetic string is not evidence"
        let executor = Executor([
            "grep": .init(text: sameText, disposition: .denied),
            "glob": .init(text: sameText)
        ])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        _ = try await engine.run(request(), historyCapture: capture(log)) { _ in }
        let saved = try #require(await log.snapshots.last)
        guard case .native(let batch) = saved.events[1].event else {
            Issue.record("Missing typed results")
            return
        }
        #expect(batch.results.map(\.kind) == [.denied, .observed])
        #expect(batch.results.allSatisfy { $0.wireText == sameText })

        let retiredLog = ReceiptStore()
        let retiredTransport = ScriptTransport([[.toolCall(.init(id: "c", name: "read_file", arguments: "{}")),
                                                  .finish(reason: "tool_calls")]])
        let retired = Executor(["read_file": .init(text: sameText, disposition: .cancelled)])
        let oldEngine = TurnEngine(transport: retiredTransport, executor: retired, approvals: Gate())
        await #expect(throws: CancellationError.self) {
            try await oldEngine.run(request(), historyCapture: capture(retiredLog)) { _ in }
        }
        let stopped = try #require(await retiredLog.snapshots.last)
        #expect(stopped.state == .interrupted && retiredTransport.requests.count == 1)
        guard case .native(let pending) = stopped.events[1].event else {
            Issue.record("Retired owner outcome was not recorded")
            return
        }
        #expect(!pending.wireWasAppended && pending.results.first?.kind == .cancelled)
        #expect(pending.results.first?.wireText == sameText)
    }

    private actor TerminalAdmissionRace {
        enum Refusal: Sendable { case exactStop, ambiguous }
        let deniedState: History.TurnState
        let refusal: Refusal
        private(set) var writes: [OrdinaryWireTurnCapture.Checkpoint] = []
        private(set) var attempts: [OrdinaryWireTurnCapture.Checkpoint] = []

        init(deniedState: History.TurnState, refusal: Refusal) {
            self.deniedState = deniedState
            self.refusal = refusal
        }

        func append(_ receipt: OrdinaryWireTurnCapture.Checkpoint) throws {
            attempts.append(receipt)
            #expect(receipt.previousRevision == writes.last?.revision)
            #expect(receipt.revision == (writes.last?.revision ?? -1) + 1)
            if receipt.turn.state == deniedState {
                switch refusal {
                case .exactStop:
                    // Test-only simulation of the exact B callback refusal
                    // before a reservation or SQL call. No mutation of writes.
                    throw OrdinaryWireTurnCapture.CaptureError.terminalAdmissionLostToStop
                case .ambiguous:
                    throw FixtureError.checkpointRejected
                }
            }
            writes.append(receipt)
        }
    }

    private actor TerminalAdmissionTransport: ChatTransport {
        let providerFailure: Bool
        private(set) var count = 0
        init(providerFailure: Bool) { self.providerFailure = providerFailure }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            count += 1
            let round = count
            let failure = providerFailure
            return AsyncThrowingStream { continuation in
                if round == 1 {
                    continuation.yield(.toolCall(.init(id: "actual-read", name: "read_file", arguments: "{}")))
                    continuation.yield(.finish(reason: "tool_calls"))
                    continuation.finish()
                } else if round == 2 {
                    continuation.yield(.text("observed terminal text"))
                    if failure { continuation.finish(throwing: FixtureError.streamInterrupted) }
                    else { continuation.yield(.finish(reason: "stop")); continuation.finish() }
                } else {
                    Issue.record("No redispatch may occur after a terminal admission refusal")
                    continuation.finish(throwing: FixtureError.streamInterrupted)
                }
            }
        }
    }

    private actor TerminalAdmissionPresentation {
        private(set) var finished = 0
        func receive(_ event: TurnEvent) {
            if case .finished = event { finished += 1 }
        }
    }

    @Test("An exact precommit Stop permits one interrupted CAS from the same revision, for both normal and provider-failure terminals",
          arguments: [false, true])
    func exactPrecommitStop(providerFailure: Bool) async throws {
        let requested: History.TurnState = providerFailure ? .failed : .completed
        let log = TerminalAdmissionRace(deniedState: requested, refusal: .exactStop)
        let transport = TerminalAdmissionTransport(providerFailure: providerFailure)
        let executor = Executor(["read_file": .init(text: "previous actual result")])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        let presenter = TerminalAdmissionPresentation()
        let owner = History.Owner(sessionID: user.sessionID, userID: user.rowID, assistantID: "a", attemptID: UUID())
        let history = OrdinaryWireTurnCapture(owner: owner, currentUser: user, checkpoint: { try await log.append($0) })
        await #expect(throws: CancellationError.self) {
            try await engine.run(request(), historyCapture: history) { await presenter.receive($0) }
        }
        #expect(await transport.count == 2)
        #expect(executor.executedNames == ["read_file"])
        #expect(await presenter.finished == 0)
        let attempts = await log.attempts
        let writes = await log.writes
        let rejected = try #require(attempts.dropLast().last)
        let accepted = try #require(attempts.last)
        #expect(rejected.turn.state == requested && accepted.turn.state == .interrupted)
        #expect(rejected.previousRevision == accepted.previousRevision && rejected.revision == accepted.revision)
        #expect(rejected.turn.owner.attemptID == owner.attemptID && accepted.turn.owner.attemptID == owner.attemptID)
        #expect(writes.map(\.revision) == Array(0..<writes.count))
        #expect(attempts.count == writes.count + 1)
        #expect(writes.last?.turn.state == .interrupted)
        let final = try #require(writes.last?.turn)
        #expect(final.events.count == 3)
        guard case .native(let batch) = final.events[1].event,
              case .assistant(let prose) = final.events[2].event else {
            Issue.record("Actual known tool result or partial text disappeared during exact Stop conversion")
            return
        }
        #expect(batch.wireWasAppended)
        #expect(batch.results.first?.kind == .observed && batch.results.first?.wireText == "previous actual result")
        #expect(prose.text == "observed terminal text")
    }

    @Test("An ambiguous terminal checkpoint failure is never retried as interrupted",
          arguments: [false, true])
    func ambiguousTerminalNeverRetries(providerFailure: Bool) async throws {
        let requested: History.TurnState = providerFailure ? .failed : .completed
        let log = TerminalAdmissionRace(deniedState: requested, refusal: .ambiguous)
        let transport = TerminalAdmissionTransport(providerFailure: providerFailure)
        let executor = Executor(["read_file": .init(text: "previous actual result")])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        let presenter = TerminalAdmissionPresentation()
        let history = OrdinaryWireTurnCapture(
            owner: .init(sessionID: user.sessionID, userID: user.rowID, assistantID: "a", attemptID: UUID()),
            currentUser: user, checkpoint: { try await log.append($0) })
        await #expect(throws: providerFailure ? FixtureError.streamInterrupted : FixtureError.checkpointRejected) {
            try await engine.run(request(), historyCapture: history) { await presenter.receive($0) }
        }
        let attempts = await log.attempts
        let writes = await log.writes
        #expect(attempts.count == writes.count + 1 && attempts.last?.turn.state == requested)
        #expect(writes.last?.turn.state == .inFlight)
        #expect(!attempts.contains { $0.turn.state == .interrupted })
        #expect(await transport.count == 2)
        #expect(executor.executedNames == ["read_file"])
        #expect(await presenter.finished == 0)
    }

    @Test func repeatBlockedIsUnsentKnownHostOutcomeNotNewPhysicalExecution() async throws {
        let log = ReceiptStore()
        let transport = ScriptTransport([
            [.toolCall(.init(id: "a", name: "list_dir", arguments: "{}")), .finish(reason: "tool_calls")]
        ])
        let executor = Executor(["list_dir": .init(text: "repeat blocked", repeatBlocked: true)])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Gate())
        let result = try await engine.run(request(), historyCapture: capture(log)) { _ in }
        #expect(result == .noFinalAnswer)
        #expect(transport.requests.count == 1)
        let saved = try #require(await log.snapshots.last)
        #expect(saved.state == .interrupted)
        guard case .native(let pending) = saved.events[1].event else { Issue.record("Missing pending repeat"); return }
        #expect(!pending.wireWasAppended)
        #expect(pending.results.first?.kind == .repeatBlocked)
        #expect(try replay(saved).allSatisfy { $0.messageIsNotNative })
    }
}

private extension DirectChatMessage {
    var messageIsNotNative: Bool { role != "tool" && toolCalls == nil }
}
