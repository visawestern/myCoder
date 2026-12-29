import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Shared ordinary predecessor and exact asynchronous queue admission")
struct OrdinarySuccessorAdmissionTests {
    private final class ProbeTransport: ChatTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [TurnRequest] = []
        var requests: [TurnRequest] { lock.lock(); defer { lock.unlock() }; return bodies }
        private func record(_ request: TurnRequest) { lock.lock(); bodies.append(request); lock.unlock() }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            record(request)
            return AsyncThrowingStream { stream in
                stream.yield(.requestStarted); stream.yield(.text("fixture final")); stream.yield(.finish(reason: "stop")); stream.finish()
            }
        }
    }

    private struct Scene {
        let store: MessageStore
        let phases: TurnPhaseCenter
    }
    @MainActor
    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let activity: WorkspaceChatActivity
        let first: Scene
        let second: Scene
        let directory: String

        init() throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let root = "/ordinary-shared-fixture-" + UUID().uuidString
            try db.insertProject(id: root, name: "fixture", path: root)
            for id in ["chat-a", "chat-b"] { try db.insertSession(id: id, projectId: root, title: id, directory: root) }
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
            let activity = WorkspaceChatActivity()
            @MainActor func scene() -> Scene {
                let phases = TurnPhaseCenter()
                activity.register(phases)
                let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
                store.currentSessionID = "chat-a"
                return .init(store: store, phases: phases)
            }
            self.db = db; self.bridge = bridge; self.activity = activity; self.directory = root
            first = scene(); second = scene()
        }

        func scope(for scene: Scene, chat: String) throws -> OrdinaryStoredHistoryScope? {
            try OrdinarySuccessorAdmission.capture(sessionID: chat, directory: directory, bridge: bridge,
                store: scene.store, phases: scene.phases, activity: activity)
        }

        func append(_ prefix: String, scene: Scene, chat: String) -> TurnPhaseCenter.Turn {
            scene.store.append(.init(id: prefix + "-u", role: .user, content: prefix), to: chat)
            let turn = scene.phases.begin(sessionID: chat, assistantID: prefix + "-a")
            scene.store.append(.init(id: prefix + "-a", role: .assistant, content: "", isStreaming: true), to: chat)
            return turn
        }

        func prepare(_ prefix: String, scene: Scene, turn: TurnPhaseCenter.Turn) async throws -> PreparedOrdinaryDirectHistory {
            try await OrdinaryDirectHistorySendService.prepare(.init(userID: prefix + "-u", directory: directory,
                rawAuthoredText: prefix, knownNotices: []), turn: turn, modelText: prefix, directParts: [],
                system: "fixture system", dialect: .native, bridge: bridge, store: scene.store, phases: scene.phases)
        }
    }

    @Test func sceneBModeSwitchCannotPostBeforeRetiredSceneACaptureSettles() async throws {
        let f = try Fixture()
        let a = f.first, b = f.second
        let ticket = try #require(f.activity.reserve("chat-a", for: a.phases))
        let old = f.append("old", scene: a, chat: "chat-a")
        let prepared = try await f.prepare("old", scene: a, turn: old)
        defer { a.store.unbindOrdinaryWirePresentation(prepared.binding); f.activity.release("chat-a", token: ticket) }
        try await prepared.capture.start(prepared.messages.last)
        _ = try await prepared.capture.beginBatch([.init(id: "old-write", name: "write_file", arguments: "{}")], assistant: "", style: .native)
        #expect(a.phases.move(to: .requesting, for: old))
        #expect(!a.store.stopAssistantReply(for: old, phases: a.phases, streamingText: "", placeholder: "stopped",
            finish: { a.phases.move(to: .cancelled, for: $0) }))
        #expect(!b.store.hasUnsettledOrdinaryWirePresentation(sessionID: "chat-a"))
        let probe = ProbeTransport()
        func attemptNonordinary(_ chat: String) async throws -> Bool {
            let scope: OrdinaryStoredHistoryScope?
            do { scope = try f.scope(for: b, chat: chat) } catch { return false }
            // Both nonordinary composer modes use this captured predecessor
            // check before their new request, not the ordinary replay path.
            try OrdinarySuccessorAdmission.recheck(scope, sessionID: chat, bridge: f.bridge,
                store: b.store, phases: b.phases, activity: f.activity)
            let turn = f.append("new-" + chat, scene: b, chat: chat)
            _ = try await DirectTurnService.run(messages: [.init(role: "user", content: "new query")], model: "fixture",
                transport: probe, sessionID: chat, phases: b.phases, turn: turn) { _ in }
            return true
        }
        #expect(throws: OrdinarySuccessorAdmission.Hold.settling) { _ = try f.scope(for: b, chat: "chat-a") }
        #expect(try await !attemptNonordinary("chat-a"))
        #expect(probe.requests.isEmpty)
        // Simulate losing the process reservation while the actual current
        // attempt remains unresolved. The independent SQL header holds too.
        f.activity.release("chat-a", token: ticket)
        #expect(throws: OrdinarySuccessorAdmission.Hold.unresolved) { _ = try f.scope(for: b, chat: "chat-a") }
        #expect(try await !attemptNonordinary("chat-a"))
        #expect(probe.requests.isEmpty)
        #expect(try await attemptNonordinary("chat-b"))
        #expect(probe.requests.count == 1)
        try await prepared.capture.result(callID: "old-write", kind: .observed, text: "fixture old write committed")
        try await prepared.capture.finish(.interrupted)
        #expect(a.store.ordinaryTerminalPresentationSaved(old))
        a.store.unbindOrdinaryWirePresentation(prepared.binding)
        #expect(try await attemptNonordinary("chat-a"))
        #expect(probe.requests.count == 2)
    }

    @Test func oneProductionQueueClaimPrecedesAdmissionAndRetainsUnadmittedIdentity() throws {
        let q = MessageQueue()
        let expectedTask = UUID()
        q.enqueue(text: "first", type: .build, sessionID: "chat-a", expectedTaskID: expectedTask)
        q.enqueue(text: "second", type: .build, sessionID: "chat-a")
        let first = try #require(q.pendingMessages.first), second = try #require(q.pendingMessages.last)
        var seen: [UUID] = []
        q.setOnProcess(waitsForAdmission: true) { seen.append($0.id) }
        q.processNext(); q.processNext()
        let stale = try #require(q.processingClaim(for: first.id))
        #expect(seen == [first.id])
        #expect(q.pendingMessages.map(\.id) == [first.id, second.id])
        #expect(q.processingClaim(for: second.id) == nil)
        #expect(!q.finishProcessing(stale))
        #expect(q.pendingMessages.first?.expectedTaskID == expectedTask)
        q.processNext()
        let live = try #require(q.processingClaim(for: first.id))
        #expect(live != stale)
        #expect(seen == [first.id, first.id])
        #expect(!q.acknowledgeProcessing(stale)); #expect(!q.finishProcessing(stale))
        #expect(q.acknowledgeProcessing(live)); #expect(!q.acknowledgeProcessing(live))
        q.processNext()
        #expect(seen == [first.id, first.id]); #expect(q.pendingMessages.map(\.id) == [second.id])
        // An explicit nonordinary force can take over an acknowledged old
        // processing attempt. Its fresh nonce survives any late old completion.
        let forced = try #require(q.reserveForcedProcessing(id: second.id, stop: {}))
        #expect(!q.finishProcessing(live))
        #expect(q.pendingMessages.map(\.id) == [second.id])
        q.cancelPending(id: second.id)
        #expect(!q.acknowledgeProcessing(forced)); #expect(!q.finishProcessing(forced))
        #expect(q.isEmpty && !q.isPaused)
    }

    @Test func completedEditedHistoryDoesNotStrandFreshOrdinaryPreparationOrPhysicalSend() async throws {
        let f = try Fixture(), a = f.first
        let old = f.append("old", scene: a, chat: "chat-a")
        let original = try await f.prepare("old", scene: a, turn: old)
        try await original.capture.start(original.messages.last)
        #expect(a.phases.move(to: .requesting, for: old))
        try await original.capture.assistant("fixture old answer")
        try await original.capture.finish(.completed)
        #expect(a.store.deliverTerminalAssistantReply(for: old, phases: a.phases, ordinaryTerminal: .completed,
            finish: { a.phases.move(to: .finished, for: $0) }, fill: { $0.content = "fixture old answer" }))
        a.store.unbindOrdinaryWirePresentation(original.binding)
        try f.db.insertMessage(id: "old-u", sessionId: "chat-a", role: "user", content: "corrected historical question")
        let capturedScope = try f.scope(for: a, chat: "chat-a")
        let scope = try #require(capturedScope)
        let snapshot = try f.bridge.readOrdinaryStoredHistory(owner: scope.owner, expectedStorage: scope.storage,
                                                               includeOrdinaryWireLedger: true)
        #expect(snapshot.rejectedRecordedTurns.contains { $0.isCurrent && $0.state == .completed })
        let next = f.append("fresh", scene: a, chat: "chat-a")
        let prepared = try await f.prepare("fresh", scene: a, turn: next)
        defer { a.store.unbindOrdinaryWirePresentation(prepared.binding) }
        #expect(prepared.messages.contains { $0.content.contains("corrected historical question") })
        let probe = ProbeTransport()
        let phases = a.phases, store = a.store
        let completion = try await DirectTurnService.run(messages: prepared.messages, model: "fixture", transport: probe,
            sessionID: "chat-a", phases: phases, turn: next, historyCapture: prepared.capture) { event in
                await MainActor.run {
                    if case .finished = event { return }
                    guard phases.receive(event, for: next) else { return }
                    if case .text(let text) = event {
                        _ = store.updateLiveAssistantReply(for: next, phases: phases) { $0.content = text }
                    }
                }
            }
        #expect(completion == .finalAnswer)
        #expect(probe.requests.count == 1)
        #expect(a.store.deliverTerminalAssistantReply(for: next, phases: a.phases, ordinaryTerminal: .completed,
            finish: { a.phases.move(to: .finished, for: $0) }, fill: { $0.content = "fixture final" }))
    }

    @Test func withdrawnClaimWakesSameChatSuccessorOnlyAfterExactOuterReservationReleases() throws {
        let f = try Fixture()
        let queue = MessageQueue()
        let chat = "chat-a"
        let phases = f.first.phases
        queue.enqueue(text: "withdrawn", type: .build, sessionID: chat)
        queue.enqueue(text: "next", type: .build, sessionID: chat)
        let first = try #require(queue.pendingMessages.first?.id)
        let next = try #require(queue.pendingMessages.last?.id)
        var received = [UUID]()
        queue.setOnProcess(mayProcess: { !f.activity.hasReservation($0.sessionID, for: phases) }, waitsForAdmission: true) {
            received.append($0.id)
        }
        queue.processNext()
        let old = try #require(queue.processingClaim(for: first))
        let outer = try #require(f.activity.reserve(chat, for: phases))
        queue.cancelPending(id: first)
        #expect(received == [first])
        #expect(queue.pendingMessages.map(\.id) == [next])
        #expect(!queue.acknowledgeProcessing(old))
        f.activity.release(chat, token: outer)
        #expect(queue.finishProcessingAfterReservationRelease(old))
        queue.processNext()
        queue.processNext()
        let live = try #require(queue.processingClaim(for: next))
        #expect(received == [first, next])
        #expect(!queue.finishProcessing(old))
        #expect(queue.processingClaim(for: next) == live)
        #expect(queue.acknowledgeProcessing(live))
        #expect(queue.finishProcessingAfterReservationRelease(live))
        #expect(queue.isEmpty)
    }

}
