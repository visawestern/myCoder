import Foundation
import SwiftUI
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Ordinary complete history send and persisted attempt binding")
struct OrdinaryDirectHistorySendServiceTests {
    private final class FakeTransport: ChatTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var captured: [TurnRequest] = []
        private let events: [TransportEvent]
        init(events: [TransportEvent] = [.requestStarted, .text("model final"), .finish(reason: "stop")]) {
            self.events = events
        }
        var requests: [TurnRequest] { lock.lock(); defer { lock.unlock() }; return captured }
        private func record(_ request: TurnRequest) {
            lock.lock(); captured.append(request); lock.unlock()
        }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            record(request)
            return AsyncThrowingStream {
                for event in events { $0.yield(event) }
                $0.finish()
            }
        }
    }

    @MainActor
    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: MessageStore
        let phases: TurnPhaseCenter
        let root: String
        let owner: OrdinaryStoredHistoryOwner

        init(oldPairs: Int = 0) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let root = "/synthetic-ordinary-history-" + UUID().uuidString
            try db.insertProject(id: root, name: "Synthetic", path: root)
            for sid in ["chat-a", "chat-b"] {
                try db.insertSession(id: sid, projectId: root, title: sid, directory: root)
            }
            for i in 0..<oldPairs {
                try db.insertMessage(id: "old-u-\(i)", sessionId: "chat-a", role: "user",
                                     content: "old-q-\(i)", isFinished: true)
                try db.insertMessage(id: "old-a-\(i)", sessionId: "chat-a", role: "assistant",
                                     content: "old-r-\(i)", isFinished: true)
            }
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
            let phases = TurnPhaseCenter()
            let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
            store.currentSessionID = "chat-b"
            store.append(.init(id: "foreign", role: .user, content: "not from this chat", isFinished: true), to: "chat-b")
            self.db = db
            self.bridge = bridge
            self.store = store
            self.phases = phases
            self.root = root
            self.owner = .init(sessionID: "chat-a", storedProjectID: root, storedDirectory: root)
        }

        func append(userID: String, assistantID: String, text: String) -> TurnPhaseCenter.Turn {
            store.append(.init(id: userID, role: .user, content: text, isFinished: true), to: owner.sessionID)
            let turn = phases.begin(sessionID: owner.sessionID, assistantID: assistantID)
            store.append(.init(id: assistantID, role: .assistant, content: "", isStreaming: true), to: owner.sessionID)
            return turn
        }

        func prepare(userID: String, turn: TurnPhaseCenter.Turn, raw: String, wire: String,
                     beforeCheckpoint: (@Sendable (OrdinaryWireHistory.TurnState) async throws -> Void)? = nil
        ) async throws -> PreparedOrdinaryDirectHistory {
            try await OrdinaryDirectHistorySendService.prepare(
                .init(userID: userID, directory: root, rawAuthoredText: raw, knownNotices: []),
                turn: turn, modelText: wire, directParts: [], system: "system fixture", dialect: .native,
                bridge: bridge, store: store, phases: phases, beforeCheckpoint: beforeCheckpoint)
        }

        func snapshot(_ binding: OrdinaryWirePresentationBinding) throws -> OrdinaryStoredHistorySnapshot {
            try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: binding.storage, includeOrdinaryWireLedger: true)
        }
    }

    @Test func actualOrdinarySendUsesEntirePersistedChatAndReplayNotVisibleTail() async throws {
        let f = try Fixture(oldPairs: 65)
        let turn = f.append(userID: "u", assistantID: "a", text: "authored")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "authored",
                                           wire: "authored plus original attached bytes")
        #expect(prepared.messages.count == 132)
        #expect(prepared.messages[1].content == "old-q-0")
        #expect(prepared.messages[130].content == "old-r-64")
        #expect(prepared.messages.last?.content == "authored plus original attached bytes")
        #expect(!prepared.messages.contains { $0.content.contains("not from this chat") })
        try prepared.admitDispatch(store: f.store, phases: f.phases)
        let transport = FakeTransport()
        let phases = f.phases, store = f.store
        let result = try await DirectTurnService.run(messages: prepared.messages, model: "fixture",
            transport: transport, sessionID: f.owner.sessionID, phases: f.phases, turn: turn,
            historyCapture: prepared.capture) { event in
                await MainActor.run {
                    if case .finished = event { return }
                    guard phases.receive(event, for: turn) else { return }
                    if case .text(let text) = event {
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) { $0.content = text }
                    }
                }
            }
        #expect(result == .finalAnswer)
        #expect(transport.requests.count == 1)
        #expect(transport.requests[0].messages.map(\.content) == prepared.messages.map(\.content))
        #expect(f.store.deliverTerminalAssistantReply(for: turn, phases: f.phases, ordinaryTerminal: .completed, finish: {
            f.phases.move(to: .finished, for: $0)
        }, fill: { $0.content = "model final" }))
        let saved = try f.snapshot(prepared.binding)
        #expect(saved.entries.last?.record.isFinished == true)
        #expect(saved.recordedTurns.filter(\.isCurrent).count == 1)
        f.store.unbindOrdinaryWirePresentation(prepared.binding)

        let nextTurn = f.append(userID: "next-u", assistantID: "next-a", text: "continue")
        let next = try await f.prepare(userID: "next-u", turn: nextTurn, raw: "continue", wire: "continue")
        defer { f.store.unbindOrdinaryWirePresentation(next.binding) }
        #expect(next.messages.count == 134)
        #expect(next.messages.suffix(3).map(\.content) ==
                ["authored plus original attached bytes", "model final", "continue"])
        #expect(f.store.messages.map(\.content) == ["not from this chat"])
    }

    @Test func stopRetiresPhaseBeforeTerminalLedgerAndOnlyThenPersistsExactStoppedBody() async throws {
        let f = try Fixture()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask")
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: turn))
        _ = f.store.updateLiveAssistantReply(for: turn, phases: f.phases) { $0.content = "partial answer" }
        #expect(!f.store.stopAssistantReply(for: turn, phases: f.phases, streamingText: "partial answer",
            placeholder: "stopped", finish: { f.phases.move(to: .cancelled, for: $0) }))
        #expect(f.phases.phase(for: turn.sessionID) == .cancelled)
        let before = try f.snapshot(prepared.binding)
        #expect(before.entries.last?.record.isFinished == false)
        try await prepared.capture.assistant("partial answer")
        try await prepared.capture.finish(.interrupted)
        let after = try f.snapshot(prepared.binding)
        #expect(after.entries.last?.record.isFinished == true)
        #expect(after.entries.last?.record.content == "partial answer")
        #expect(after.recordedTurns.first?.turn.state == .interrupted)
    }

    @Test func staleTurnAdmissionAndMismatchedCurrentRowDoNotFallBackToVisibleChat() async throws {
        let f = try Fixture()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        await #expect(throws: (any Error).self) {
            try await f.prepare(userID: "u", turn: turn, raw: "different", wire: "different")
        }
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask")
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        _ = f.phases.begin(sessionID: f.owner.sessionID, assistantID: "a")
        #expect(throws: CancellationError.self) {
            try prepared.admitDispatch(store: f.store, phases: f.phases)
        }
        let saved = try f.snapshot(prepared.binding)
        #expect(saved.recordedTurns.isEmpty)
    }
    private enum InjectedFailure: Error { case storageUnavailable }

    /// Suspends the real terminal checkpoint at its post-reservation/pre-SQL
    /// boundary. No fake success can bypass the actual storage writer.
    private actor TerminalGate {
        private var entered = false
        private var exitedBeforeEntry = false
        private var entryWaiter: CheckedContinuation<Bool, Never>?
        private var writeWaiter: CheckedContinuation<Void, Error>?

        func beforeCheckpoint(_ state: OrdinaryWireHistory.TurnState) async throws {
            guard state == .completed else { return }
            try await withCheckedThrowingContinuation { continuation in
                writeWaiter = continuation
                entered = true
                entryWaiter?.resume(returning: true)
                entryWaiter = nil
            }
        }

        func awaitEntry() async -> Bool {
            if entered { return true }
            if exitedBeforeEntry { return false }
            return await withCheckedContinuation { entryWaiter = $0 }
        }

        func terminalExited() {
            guard !entered else { return }
            exitedBeforeEntry = true
            entryWaiter?.resume(returning: false)
            entryWaiter = nil
        }

        func release(success: Bool) {
            if success { writeWaiter?.resume(returning: ()) }
            else { writeWaiter?.resume(throwing: InjectedFailure.storageUnavailable) }
            writeWaiter = nil
        }
    }

    @Test func terminalReservationWinsStopDuringRealDurableSaveAndReleasesAfterPresentation() async throws {
        let f = try Fixture()
        let gate = TerminalGate()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask",
                                           beforeCheckpoint: { try await gate.beforeCheckpoint($0) })
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: turn))
        try await prepared.capture.assistant("final")
        _ = f.store.updateLiveAssistantReply(for: turn, phases: f.phases) { $0.content = "final" }
        let terminal = Task {
            do { try await prepared.capture.finish(.completed) }
            catch {
                await gate.terminalExited()
                throw error
            }
            await gate.terminalExited()
        }
        try #require(await gate.awaitEntry())
        #expect(f.phases.isOrdinaryTerminalReserved(turn))
        #expect(f.phases.committedOrdinaryTerminalState(for: turn) == nil)
        #expect(!f.phases.move(to: .cancelled, for: turn))
        #expect(!f.phases.move(to: .finished, for: turn))
        #expect(!f.store.stopAssistantReply(for: turn, phases: f.phases, streamingText: "wrong",
            placeholder: "stopped", finish: { f.phases.move(to: .cancelled, for: $0) }))
        #expect(!f.store.deliverTerminalAssistantReply(for: turn, phases: f.phases,
            finish: { f.phases.move(to: .finished, for: $0) }, fill: { $0.content = "premature" }))
        #expect(try f.snapshot(prepared.binding).recordedTurns.first?.turn.state == .inFlight)
        #expect(throws: CancellationError.self) { try prepared.admitDispatch(store: f.store, phases: f.phases) }
        await gate.release(success: true)
        try await terminal.value
        #expect(f.phases.committedOrdinaryTerminalState(for: turn) == .completed)
        #expect(!f.store.stopAssistantReply(for: turn, phases: f.phases, streamingText: "wrong",
            placeholder: "stopped", finish: { f.phases.move(to: .cancelled, for: $0) }))
        #expect(!f.phases.move(to: .finished, for: turn))
        #expect(!f.store.deliverTerminalAssistantReply(for: turn, phases: f.phases,
            finish: { f.phases.move(to: .finished, for: $0) }, fill: { $0.content = "generic" }))
        #expect(f.store.deliverTerminalAssistantReply(for: turn, phases: f.phases, ordinaryTerminal: .completed,
            finish: { f.phases.move(to: .finished, for: $0) }, fill: { $0.content = "final" }))
        #expect(!f.phases.isOrdinaryTerminalReserved(turn))
        let snapshot = try f.snapshot(prepared.binding)
        #expect(snapshot.entries.last?.record.isFinished == true)
        #expect(snapshot.entries.last?.record.content == "final")
        #expect(snapshot.recordedTurns.first?.turn.state == .completed)
    }

    @Test func terminalStorageFailureReleasesOnlyItsTicketAndCannotClaimCompletion() async throws {
        let f = try Fixture()
        let gate = TerminalGate()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask",
                                           beforeCheckpoint: { try await gate.beforeCheckpoint($0) })
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: turn))
        try await prepared.capture.assistant("answer")
        let terminal = Task {
            do { try await prepared.capture.finish(.completed) }
            catch {
                await gate.terminalExited()
                throw error
            }
            await gate.terminalExited()
        }
        try #require(await gate.awaitEntry())
        #expect(f.phases.isOrdinaryTerminalReserved(turn))
        await gate.release(success: false)
        await #expect(throws: InjectedFailure.self) { try await terminal.value }
        #expect(!f.phases.isOrdinaryTerminalReserved(turn))
        #expect(f.phases.isActive(turn))
        #expect(!f.store.stopAssistantReply(for: turn, phases: f.phases, streamingText: "partial",
            placeholder: "stopped", finish: { f.phases.move(to: .cancelled, for: $0) }))
        #expect(f.phases.phase(for: turn.sessionID) == .cancelled)
        let snapshot = try f.snapshot(prepared.binding)
        #expect(snapshot.entries.last?.record.isFinished == false)
        #expect(snapshot.recordedTurns.first?.turn.state == .inFlight)
    }

    @Test func staleReservationAndFailureCannotMutateReplacementAttemptOrItsTicket() async throws {
        let f = try Fixture()
        let gate = TerminalGate()
        let old = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: old, raw: "ask", wire: "ask",
                                           beforeCheckpoint: { try await gate.beforeCheckpoint($0) })
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: old))
        try await prepared.capture.assistant("old-only")
        let terminal = Task {
            do { try await prepared.capture.finish(.completed) }
            catch {
                await gate.terminalExited()
                throw error
            }
            await gate.terminalExited()
        }
        try #require(await gate.awaitEntry())
        let successor = f.append(userID: "u2", assistantID: "a2", text: "different")
        #expect(f.phases.move(to: .requesting, for: successor))
        let nextTicket = try #require(f.phases.reserveOrdinaryTerminal(.completed, for: successor))
        await gate.release(success: true)
        await #expect(throws: CancellationError.self) { try await terminal.value }
        #expect(f.phases.ownsOrdinaryTerminalReservation(nextTicket))
        #expect(f.phases.isActive(successor))
        let snapshot = try f.snapshot(prepared.binding)
        #expect(snapshot.recordedTurns.first?.turn.state == .inFlight)
        #expect(snapshot.entries.last?.record.id == "a2")
        #expect(snapshot.entries.last?.record.isFinished == false)
        #expect(snapshot.entries.last?.record.content == "")
        f.phases.releaseOrdinaryTerminal(nextTicket)
    }

    @Test func interruptedNoFinalOutcomeMarksPresentationAsInterruptedAndNotSuccess() async throws {
        let f = try Fixture()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask")
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: turn))
        try await prepared.capture.assistant("partial")
        try await prepared.capture.finish(.interrupted)
        #expect(f.phases.committedOrdinaryTerminalState(for: turn) == .interrupted)
        #expect(!f.phases.move(to: .finished, for: turn))
        #expect(f.store.deliverTerminalAssistantReply(for: turn, phases: f.phases, ordinaryTerminal: .interrupted,
            finish: { f.phases.move(to: .failed(reason: "no final answer"), for: $0) },
            fill: { $0.content = "partial" }))
        let snapshot = try f.snapshot(prepared.binding)
        #expect(snapshot.entries.last?.record.isFinished == true)
        #expect(snapshot.recordedTurns.first?.turn.state == .interrupted)
        let row = f.bridge.loadMessages(sessionId: f.owner.sessionID).last
        #expect(row?.wasInterrupted == true)
        #expect(row?.content == "partial")
    }

    @Test func explicitComposerOrdinaryAdmissionNeverLosesAnAbsentOwnerToLegacy() throws {
        let missing = OrdinaryDirectHistoryInput(userID: nil, directory: nil, rawAuthoredText: "ask", knownNotices: [])
        let admission = DirectOpenAIHistoryAdmission.composer(mode: .normal, input: missing)
        guard case .ordinary(let input) = admission else {
            Issue.record("Ordinary selection unexpectedly became another history path")
            return
        }
        #expect(input.userID == nil && input.directory == nil)
        if case .pointContext = DirectOpenAIHistoryAdmission.composer(mode: .pointContext, input: missing) {} else {
            Issue.record("Point selection unexpectedly entered ordinary history")
        }
        #expect(DirectOpenAIHistoryAdmission.composer(mode: .orchestrator, input: missing).usesOrchestratorAdvice)
        #expect(!admission.usesOrchestratorAdvice)
    }

    @Test func stopWinningBeforeTerminalReservationCommitsInterruptedNotUnknownOrCompleted() async throws {
        let f = try Fixture()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask")
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        try await prepared.capture.start(prepared.messages.last)
        #expect(f.phases.move(to: .requesting, for: turn))
        try await prepared.capture.assistant("received before Stop")
        #expect(!f.store.stopAssistantReply(for: turn, phases: f.phases, streamingText: "received before Stop",
            placeholder: "stopped", finish: { f.phases.move(to: .cancelled, for: $0) }))
        #expect(f.phases.phase(for: turn.sessionID) == .cancelled)
        // Use an uncancelled task to reproduce the tiny gap: the provider's
        // terminal actor passed a cancellation check before the UI won Stop.
        await #expect(throws: OrdinaryWireTurnCapture.CaptureError.terminalAdmissionLostToStop) {
            try await prepared.capture.finish(.completed)
        }
        let snapshot = try f.snapshot(prepared.binding)
        #expect(snapshot.recordedTurns.first?.turn.state == .interrupted)
        #expect(snapshot.entries.last?.record.isFinished == true)
        #expect(snapshot.entries.last?.record.content == "received before Stop")
        #expect(!f.phases.isOrdinaryTerminalReserved(turn))
    }

    @MainActor
    private final class FinalEventReceipt {
        var count = 0
        func record(_ event: TurnEvent) {
            if case .finished = event { count += 1 }
        }
    }

    @Test func cancellationAfterTerminalReservationCannotEraseDurablyCommittedActualEngineAnswer() async throws {
        let f = try Fixture()
        let gate = TerminalGate()
        let turn = f.append(userID: "u", assistantID: "a", text: "ask")
        let prepared = try await f.prepare(userID: "u", turn: turn, raw: "ask", wire: "ask",
                                           beforeCheckpoint: { try await gate.beforeCheckpoint($0) })
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        let transport = FakeTransport()
        let events = FinalEventReceipt()
        let phases = f.phases, store = f.store
        let engine = Task {
            do {
                let completion = try await DirectTurnService.run(messages: prepared.messages, model: "fixture",
                    transport: transport, sessionID: f.owner.sessionID, phases: phases, turn: turn,
                    historyCapture: prepared.capture) { event in
                        await MainActor.run {
                            events.record(event)
                            if case .finished = event { return }
                            guard phases.receive(event, for: turn) else { return }
                            if case .text(let text) = event {
                                _ = store.updateLiveAssistantReply(for: turn, phases: phases) { $0.content = text }
                            }
                        }
                    }
                await gate.terminalExited()
                return completion
            } catch {
                await gate.terminalExited()
                throw error
            }
        }
        try #require(await gate.awaitEntry())
        #expect(phases.isOrdinaryTerminalReserved(turn))
        #expect(events.count == 0)
        // Simulate external cancellation after actual final model output but
        // before the admitted terminal SQLite checkpoint completes.
        engine.cancel()
        await gate.release(success: true)
        #expect(try await engine.value == .finalAnswer)
        #expect(events.count == 1)
        #expect(transport.requests.count == 1)
        #expect(phases.committedOrdinaryTerminalState(for: turn) == .completed)
        #expect(!store.stopAssistantReply(for: turn, phases: phases, streamingText: "wrong",
            placeholder: "stopped", finish: { phases.move(to: .cancelled, for: $0) }))
        #expect(store.deliverTerminalAssistantReply(for: turn, phases: phases, ordinaryTerminal: .completed,
            finish: { phases.move(to: .finished, for: $0) }, fill: { $0.content = "model final" }))
        let snapshot = try f.snapshot(prepared.binding)
        #expect(snapshot.entries.last?.record.isFinished == true)
        #expect(snapshot.entries.last?.record.content == "model final")
        #expect(snapshot.recordedTurns.first?.turn.state == .completed)
    }


    /// A real engine mutation returns its fixture receipt only after Stop.
    /// Awaiting a continuation here deliberately models a physical operation
    /// that cannot be cancelled after its side effect has already begun.
    private actor SlowMutation: TurnToolExecuting {
        private var calls = 0
        private var entered = false
        private var ended = false
        private var released = false
        private var entryWaiter: CheckedContinuation<Bool, Never>?
        private var releaseWaiter: CheckedContinuation<Void, Never>?

        func execute(_ call: WebToolCall) async -> String { await executeOutcome(call).text }
        func executeOutcome(_ call: WebToolCall) async -> TurnToolExecution {
            calls += 1
            entered = true
            entryWaiter?.resume(returning: true)
            entryWaiter = nil
            if !released { await withCheckedContinuation { releaseWaiter = $0 } }
            return .init(text: "FIXTURE_MUTATION_COMMITTED_ONCE")
        }
        func waitUntilEntered() async -> Bool {
            if entered { return true }
            if ended { return false }
            return await withCheckedContinuation { entryWaiter = $0 }
        }
        func engineExited() {
            ended = true
            entryWaiter?.resume(returning: false)
            entryWaiter = nil
        }
        func release() {
            released = true
            releaseWaiter?.resume()
            releaseWaiter = nil
        }
        func count() -> Int { calls }
    }

    private struct AllowMutation: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    @Test func slowMutationStopHoldsSuccessorQueueUntilReceiptAndFreshSendDoesNotRepeat() async throws {
        let f = try Fixture()
        let old = f.append(userID: "u", assistantID: "a", text: "perform once")
        let prepared = try await f.prepare(userID: "u", turn: old, raw: "perform once", wire: "perform once")
        defer { f.store.unbindOrdinaryWirePresentation(prepared.binding) }
        let slow = SlowMutation()
        let transport = FakeTransport(events: [
            .requestStarted,
            .toolCall(.init(id: "write-once", name: "write_file", arguments: #"{"path":"fixture","content":"x"}"#)),
            .finish(reason: "tool_calls")
        ])
        let engine = TurnEngine(transport: transport, executor: slow, approvals: AllowMutation())
        let request = TurnRequest(messages: prepared.messages, model: "fixture", toolMessageStyle: .native)
        #expect(f.phases.move(to: .requesting, for: old))
        let task = Task {
            do { _ = try await engine.run(request, historyCapture: prepared.capture) { _ in } }
            catch { await slow.engineExited(); throw error }
            await slow.engineExited()
        }
        defer { task.cancel(); Task { await slow.release() } }
        try #require(await slow.waitUntilEntered())
        #expect(transport.requests.count == 1)
        #expect(await slow.count() == 1)

        let queue = MessageQueue()
        queue.enqueue(text: "continue", type: .build, sessionID: f.owner.sessionID)
        queue.enqueue(text: "independent", type: .build, sessionID: "chat-b")
        let firstID = try #require(queue.pendingMessages.first?.id)
        var dequeued: [String] = []
        queue.setOnProcess(mayProcess: { !f.store.hasUnsettledOrdinaryWirePresentation(sessionID: $0.sessionID) }) {
            dequeued.append($0.text)
        }
        #expect(!f.store.stopAssistantReply(for: old, phases: f.phases, streamingText: "", placeholder: "stopped",
            finish: { f.phases.move(to: .cancelled, for: $0) }))
        task.cancel()
        #expect(f.phases.phase(for: old.sessionID) == .cancelled)
        #expect(f.store.hasUnsettledOrdinaryWirePresentation(sessionID: old.sessionID))
        #expect(!f.store.hasUnsettledOrdinaryWirePresentation(sessionID: "chat-b"))
        queue.processNext()
        queue.processNext()
        #expect(dequeued == ["independent"])
        #expect(queue.pendingMessages.map(\.id) == [firstID])
        #expect(transport.requests.count == 1)
        #expect(try f.snapshot(prepared.binding).recordedTurns.first?.turn.state == .inFlight)

        await slow.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        let stopped = try f.snapshot(prepared.binding)
        let oldLedger = try #require(stopped.recordedTurns.first)
        #expect(oldLedger.turn.state == .interrupted)
        #expect(stopped.entries.last?.record.isFinished == true)
        #expect(f.store.ordinaryTerminalPresentationSaved(old))
        #expect(await slow.count() == 1)
        f.store.unbindOrdinaryWirePresentation(prepared.binding)
        #expect(!f.store.hasUnsettledOrdinaryWirePresentation(sessionID: old.sessionID))
        queue.processNext()
        #expect(dequeued == ["independent", "continue"])
        #expect(queue.isEmpty)

        let next = f.append(userID: "u2", assistantID: "a2", text: "continue")
        let fresh = try await f.prepare(userID: "u2", turn: next, raw: "continue", wire: "continue")
        defer { f.store.unbindOrdinaryWirePresentation(fresh.binding) }
        #expect(fresh.messages.contains { $0.content.contains("FIXTURE_MUTATION_COMMITTED_ONCE") })
        let nextTransport = FakeTransport()
        try fresh.admitDispatch(store: f.store, phases: f.phases)
        let phases = f.phases, store = f.store
        let finished = try await DirectTurnService.run(messages: fresh.messages, model: "fixture",
            transport: nextTransport, sessionID: f.owner.sessionID, phases: phases, turn: next,
            historyCapture: fresh.capture) { event in
                await MainActor.run {
                    if case .finished = event { return }
                    guard phases.receive(event, for: next) else { return }
                    if case .text(let text) = event {
                        _ = store.updateLiveAssistantReply(for: next, phases: phases) { $0.content = text }
                    }
                }
            }
        #expect(finished == .finalAnswer)
        #expect(nextTransport.requests.count == 1)
        #expect(await slow.count() == 1)
        #expect(f.store.deliverTerminalAssistantReply(for: next, phases: f.phases, ordinaryTerminal: .completed,
            finish: { f.phases.move(to: .finished, for: $0) }, fill: { $0.content = "model final" }))
    }

    @Test func persistedUnsettledAttemptWithoutLiveBindingDeniesNewPreparation() async throws {
        let f = try Fixture()
        let old = f.append(userID: "u", assistantID: "a", text: "operation")
        let prepared = try await f.prepare(userID: "u", turn: old, raw: "operation", wire: "operation")
        try await prepared.capture.start(prepared.messages.last)
        _ = try await prepared.capture.beginBatch([.init(id: "unknown-write", name: "write_file", arguments: "{}")],
                                                  assistant: "", style: .native)
        f.store.unbindOrdinaryWirePresentation(prepared.binding)
        #expect(!f.store.hasUnsettledOrdinaryWirePresentation(sessionID: old.sessionID))
        let next = f.append(userID: "u2", assistantID: "a2", text: "continue")
        // Simulate a lost terminal checkpoint. No request is permitted even
        // after the in-memory writer is gone; this needs explicit recovery.
        await #expect(throws: OrdinaryDirectHistoryFailure.unresolvedPriorAttempt) {
            _ = try await f.prepare(userID: "u2", turn: next, raw: "continue", wire: "continue")
        }
        #expect(!f.store.hasUnsettledOrdinaryWirePresentation(sessionID: next.sessionID))
        #expect(try f.snapshot(prepared.binding).recordedTurns.count == 1)
        #expect(try f.snapshot(prepared.binding).recordedTurns.first?.turn.state == .inFlight)
    }
}
