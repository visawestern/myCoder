#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("Mounted ordinary agent partial-terminal handler and explicit retry", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
                 && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeOrdinaryPartialFailureHandlerTests {
    nonisolated private static let prompt = "Synthetic original user request"
    nonisolated private static let partial = "Observed partial response"
    nonisolated private static let reasoning = "Observed private fixture reasoning "
    nonisolated private static let usage = UsageCapture(promptTokens: 33, completionTokens: 7,
                                            modelID: "fixture", providerID: "synthetic")

    /// Real TurnEngine consumes this fake. No custom provider, shared network
    /// configuration, credentials, tools, approvals, or fallback can be reached.
    private struct PartialTransport: ChatTransport, Sendable {
        let text: String
        let requests = SendableBox<[[String]]>([])
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests.mutate { $0.append(request.messages.map { $0.role + ":" + $0.content }) }
            return AsyncThrowingStream { continuation in
                continuation.yield(.requestStarted)
                continuation.yield(.reasoning(NativeOrdinaryPartialFailureHandlerTests.reasoning))
                continuation.yield(.text(text))
                continuation.yield(.usage(NativeOrdinaryPartialFailureHandlerTests.usage))
                continuation.finish(throwing: DirectStreamPartialReplyInterrupted())
            }
        }
    }

    @MainActor private final class InvisibleWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor private final class Mounted {
        let state: AppState
        let bridge: DatabaseBridge
        let defaults: TestDefaults
        let store: MessageStore
        let primary: ChatSession
        let other: ChatSession
        let user: Message
        let assistant: Message
        let foreign: Message
        let probe: MountedOrdinaryPartialFailureProbe
        let window: InvisibleWindow
        let panel: ChatPanelView

        init() async throws {
            try #require(TestRunDetector.isRunningTests)
            let defaults = TestDefaults("native-ordinary-partial-failure")
            let temporary = FileManager.default.temporaryDirectory
            let root = temporary.appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString,
                                                        isDirectory: true)
            let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: root)
            try #require(bridge.db.isInMemory && bridge.db.dbPath == ":memory:")
            let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge)
            let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment)
            let primary = ChatSession(title: "Synthetic A", directory: ChatSession.standaloneProjectKey,
                                      contextModeRaw: ContextMode.normal.rawValue)
            let other = ChatSession(title: "Synthetic B", directory: ChatSession.standaloneProjectKey,
                                    contextModeRaw: ContextMode.normal.rawValue)
            for session in [primary, other] {
                bridge.createSession(id: session.id, projectId: ChatSession.standaloneProjectKey,
                                     title: session.title, directory: session.directory)
            }
            state.sessions = [primary, other]
            state.selectedSession = primary
            let store = MessageStore(bridge: bridge, historyTurnPhases: environment.turnPhases,
                                     initialRenderAppearance: (.black, true))
            store.currentSessionID = primary.id
            let user = Message(role: .user, content: NativeOrdinaryPartialFailureHandlerTests.prompt, isFinished: true)
            let assistant = Message(role: .assistant, content: "", isStreaming: true,
                                    parts: [.compiledContext("Fixture context receipt")])
            let foreign = Message(role: .assistant, content: "Foreign draft", isStreaming: true)
            store.append(user, to: primary.id)
            store.append(assistant, to: primary.id)
            store.append(foreign, to: other.id)
            let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge,
                                                            defaults: defaults, sessionID: primary.id)
            var candidate = ChatPanelView(messageStore: store, didEvaluateFeedBody: { _ in })
            candidate.mountedOrdinaryPartialFailureProbe = probe
            let content = candidate.environmentObject(state).environment(environment).environment(state.uiServices)
                .defaultAppStorage(defaults).frame(width: 480, height: 320)
            _ = NSApplication.shared
            let screens = NSScreen.screens.map(\.frame)
            let x = (screens.map(\.minX).min() ?? 0) - 20_000
            let y = (screens.map(\.minY).min() ?? 0) - 20_000
            let window = InvisibleWindow(contentRect: NSRect(x: x, y: y, width: 480, height: 320),
                                         styleMask: [.borderless], backing: .buffered, defer: false)
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            let host = NSHostingView(rootView: content)
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: x, y: y))
            window.orderBack(nil)
            var mountedSuccessfully = false
            defer {
                if !mountedSuccessfully {
                    probe.clear()
                    window.contentView = nil
                    window.close()
                    defaults.removeDomain()
                }
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while !probe.isReady && ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                _ = host.fittingSize
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(12))
            }
            let installed = try #require(probe.takeOnce(), "The actual panel's dynamic properties must mount")
            #expect(installed.messageStore === store)
            #expect(window.alphaValue == 0 && !window.isKeyWindow && !window.isMainWindow)
            self.panel = installed
            self.state = state
            self.defaults = defaults
            self.bridge = bridge
            self.store = store
            self.primary = primary
            self.other = other
            self.user = user
            self.assistant = assistant
            self.foreign = foreign
            self.probe = probe
            self.window = window
            mountedSuccessfully = true
        }

        func close() {
            probe.clear()
            window.contentView = nil
            window.close()
            defaults.removeDomain()
        }

        var phases: TurnPhaseCenter { state.environment.turnPhases }

        func begin() -> TurnPhaseCenter.Turn {
            let turn = state.beginGeneration(sessionID: primary.id, assistantID: assistant.id, awaitingDispatch: true)
            panel.currentAssistantTurn = turn
            panel.currentAssistantMessageID = assistant.id
            panel.streamingText = "PREVIOUS UI buffer, not provider text"
            state.isLoading = true
            return turn
        }

        /// Emit through the real engine and reducer, but perform settlement by
        /// the same handler called by the actual DirectOpenAI catch. The test
        /// replaces only the external transport; it never invents a result.
        func interrupted(turn: TurnPhaseCenter.Turn, text: String,
                         beforeSettlement: () -> Void = {}) async throws -> (Error, PartialTransport) {
            let engineState = DirectTurnEngineState()
            let transport = PartialTransport(text: text)
            let expected = [DirectChatMessage(role: "user", content: user.content)]
            let capturedPanel = panel
            let owner = primary.id
            let assistantID = assistant.id
            let thrown: Error?
            do {
                _ = try await DirectTurnService.run(messages: expected, model: "fixture",
                    transport: transport, sessionID: owner, phases: phases, turn: turn) { event in
                    await capturedPanel.reduceEngineEvent(event, assistantID: assistantID, sessionID: owner,
                         projectRoot: "", isProjectless: true, state: engineState, turn: turn)
                }
                thrown = nil
            } catch { thrown = error }
            let error = try #require(thrown)
            try #require(error is DirectStreamPartialReplyInterrupted)
            #expect(transport.requests.value == [["user:" + user.content]])
            #expect(engineState.finalText == text)
            #expect(engineState.reasoningChunks.joined() == NativeOrdinaryPartialFailureHandlerTests.reasoning)
            if let priorRow = store.messages(in: owner).first(where: { $0.id == assistantID }) {
                #expect(priorRow.parts.filter { part in
                    if case .compiledContext("Fixture context receipt") = part { return true }
                    return false
                }.count == 1)
            } else {
                Issue.record("The live owned assistant row disappeared before settlement")
            }
            beforeSettlement()
            panel.settleOpenAIDirectFailure(error, cancelled: false, for: turn, finishesTurn: true,
                                           engineState: engineState, usageRecorder: nil)
            return (error, transport)
        }

        func saved(_ sessionID: String, messageID: String) -> Message? {
            bridge.loadMessages(sessionId: sessionID).first { $0.id == messageID }
        }
    }

    @Test("Real engine failure becomes an owned interrupted row and requires explicit current-visit retry",
          arguments: [false, true])
    func terminalAndRetry(reasoningOnly: Bool) async throws {
        let fixture = try await Mounted()
        defer { fixture.close() }
        let text = reasoningOnly ? "" : Self.partial
        let turn = fixture.begin()
        var observed: Message?
        var observedFull: Message?
        var observedRaw: [MessagePartRecord]?
        var observedPhase: TurnPhase?
        #expect(fixture.phases.observeTerminal(for: turn) { phase in
            observedPhase = phase
            observed = fixture.saved(fixture.primary.id, messageID: fixture.assistant.id)
            observedFull = fixture.bridge.loadMessagesFull(sessionId: fixture.primary.id)
                .first { $0.id == fixture.assistant.id }
            observedRaw = try? fixture.bridge.db.getMessageParts(messageId: fixture.assistant.id)
        })
        let (error, wire) = try await fixture.interrupted(turn: turn, text: text)
        #expect(observedPhase == .failed(reason: error.localizedDescription))
        let row = try #require(observed)
        #expect(row.content == text)
        #expect(row.reasoning == Self.reasoning)
        #expect(row.isFinished && row.wasInterrupted && !row.isStreaming)
        // Usage is stored in SQL columns, not hydrated into a lite chat row.
        let live = try #require(fixture.store.messages(in: fixture.primary.id).last)
        #expect(live.usage == Self.usage)
        let records = try fixture.bridge.db.getMessagesBySession(sessionId: fixture.primary.id)
        let stored = try #require(records.first { $0.id == fixture.assistant.id })
        #expect(stored.promptTokens == Self.usage.promptTokens)
        #expect(stored.completionTokens == Self.usage.completionTokens)
        // Lite chat rows intentionally omit the heavy compiled-context bytes.
        // Verify the lazy placeholder AND the exact full/physical receipt at
        // the terminal observer, rather than treating deliberate laziness as loss.
        #expect(row.parts.filter { part in
            if case .compiledContext("") = part { return true }
            return false
        }.count == 1)
        let full = try #require(observedFull)
        #expect(full.id == row.id && full.content == text && full.wasInterrupted)
        #expect(full.parts.filter { part in
            if case .compiledContext("Fixture context receipt") = part { return true }
            return false
        }.count == 1)
        let raw = try #require(observedRaw)
        let contexts = raw.filter { $0.type == "compiled_context" }
        let persistedContext = try #require(contexts.first)
        #expect(contexts.count == 1 && persistedContext.messageId == fixture.assistant.id)
        #expect(persistedContext.content?.utf8.elementsEqual("Fixture context receipt".utf8) == true)
        #expect(row.parts.contains { part in
            if case .orchestratorNote(let note) = part { return note.contains(error.localizedDescription) }
            return false
        })
        #expect(!row.content.contains(error.localizedDescription))
        #expect(fixture.store.messages(in: fixture.primary.id).map(\.id) == [fixture.user.id, fixture.assistant.id])
        #expect(fixture.phases.retrySignal(for: turn) == nil)
        #expect(fixture.panel.currentAssistantTurn == nil && !fixture.state.isLoading)
        #expect(fixture.panel.streamingText.isEmpty && fixture.panel.currentAssistantMessageID == nil)
        #expect(fixture.panel.messageQueue.isEmpty && fixture.panel.currentTask == nil)
        #expect(MessageEditLogic.canResend(row))

        // This is the live Retry action on the mounted panel. It offers the
        // original user request, not the partial answer, host failure or a new message.
        fixture.panel.retryAssistantMessage(messageID: fixture.assistant.id)
        let stale = try #require(fixture.panel.retryDialog.current)
        #expect(stale.prompt == Self.prompt && stale.id.messageID == fixture.user.id)
        #expect(fixture.panel.messageQueue.isEmpty)
        // Keep the actual queue path busy even if a stale consent regression
        // occurs; there is no path to a real dispatch from this test.
        fixture.state.isLoading = true
        fixture.state.selectedSession = fixture.other
        fixture.store.currentSessionID = fixture.other.id
        fixture.state.selectedSession = fixture.primary
        fixture.store.currentSessionID = fixture.primary.id
        fixture.panel.confirmRetrySend(presentedID: stale.id)
        #expect(fixture.panel.retryDialog.current == nil && fixture.panel.messageQueue.isEmpty)
        fixture.panel.retryAssistantMessage(messageID: fixture.assistant.id)
        let admitted = try #require(fixture.panel.retryDialog.current)
        #expect(admitted.id != stale.id && admitted.prompt == Self.prompt)
        fixture.panel.confirmRetrySend(presentedID: stale.id)
        #expect(fixture.panel.retryDialog.current?.id == admitted.id && fixture.panel.messageQueue.isEmpty)
        fixture.panel.confirmRetrySend(presentedID: admitted.id)
        fixture.panel.confirmRetrySend(presentedID: admitted.id)
        let queued = fixture.panel.messageQueue.pendingMessages
        #expect(queued.count == 1 && queued.first?.text == Self.prompt)
        #expect(queued.first?.sessionID == fixture.primary.id)
        #expect(fixture.panel.retryDialog.current == nil && fixture.panel.currentTask == nil)
        #expect(wire.requests.value == [["user:" + Self.prompt]])
        #expect(fixture.saved(fixture.primary.id, messageID: fixture.assistant.id)?.content == text)
        let reloaded = try #require(fixture.bridge.loadMessagesFull(sessionId: fixture.primary.id)
            .first { $0.id == fixture.assistant.id })
        #expect(reloaded.parts.filter {
            if case .compiledContext("Fixture context receipt") = $0 { return true }
            return false
        }.count == 1)
        fixture.state.isLoading = false
    }

    @Test("A terminal context and route receipt survive a fresh SQLite connection while lite rows stay lazy")
    func terminalFooterSurvivesFileReopen() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("mycoder-terminal-footer-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let file = root.appendingPathComponent("fixture.sqlite")
        var database = DatabaseManager(preparingAt: file)
        defer {
            database.disconnectForReset()
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Synthetic terminal receipt cleanup failed: \(error)") }
        }
        try #require(!database.isInMemory && database.dbPath.utf8.elementsEqual(file.path.utf8))
        try #require(FileManager.default.fileExists(atPath: file.path))
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        let owner = "synthetic-terminal-owner"
        try database.insertSession(id: owner, projectId: ChatSession.standaloneProjectKey,
            title: "Synthetic terminal owner", directory: ChatSession.standaloneProjectKey)
        var row = Message(id: "synthetic-terminal-assistant", role: .assistant,
            content: "", isStreaming: true,
            parts: [.compiledContext("Fixture context receipt"), .routeInfo(chips: ["Fixture route"])])
        try #require(bridge.saveMessageReportingFailure(row, sessionId: owner))
        row.parts = MessageResponseMergeLogic.mergedDisplayParts(existing: row.parts,
            into: [.text(Self.partial)])
        MessageResponseMergeLogic.finalizeInterruptedTransportReply(&row, finalText: Self.partial,
            reasoning: Self.reasoning, timeline: [], usage: Self.usage, rawEvents: [],
            failureNotice: "Synthetic transport interruption", reasoningStartedAt: nil, finishedAt: Date())
        try #require(bridge.saveMessageReportingFailure(row, sessionId: owner))
        let originalGeneration = try #require(database.startupReadReceipt)
        database.disconnectForReset()
        #expect(database.startupReadReceipt == nil && database.db == nil)
        database = DatabaseManager(preparingAt: file)
        try #require(!database.isInMemory && database.dbPath.utf8.elementsEqual(file.path.utf8))
        let reopenedGeneration = try #require(database.startupReadReceipt)
        #expect(reopenedGeneration != originalGeneration)
        let reopened = DatabaseBridge(db: database, projectHomeDirectory: root)
        let lite = try #require(reopened.loadMessages(sessionId: owner).last)
        #expect(lite.content == Self.partial && lite.wasInterrupted && lite.id == row.id)
        #expect(lite.parts.filter {
            if case .compiledContext("") = $0 { return true }
            return false
        }.count == 1)
        let full = try #require(reopened.loadMessagesFull(sessionId: owner).last)
        #expect(full.parts.filter {
            if case .compiledContext("Fixture context receipt") = $0 { return true }
            return false
        }.count == 1)
        #expect(full.parts.filter {
            if case .routeInfo(let chips) = $0 { return chips == ["Fixture route"] }
            return false
        }.count == 1)
        let raw = try database.getMessageParts(messageId: row.id)
        let contexts = raw.filter { $0.type == "compiled_context" && $0.messageId == row.id }
        #expect(contexts.count == 1)
        #expect(contexts.first?.content?.utf8.elementsEqual("Fixture context receipt".utf8) == true)
    }

    @Test("Switching visible owner before failure preserves the foreign live panel and both database rows")
    func terminalStaysInOriginalChat() async throws {
        let fixture = try await Mounted()
        defer { fixture.close() }
        let original = fixture.begin()
        var foreignTurn: TurnPhaseCenter.Turn?
        let (error, _) = try await fixture.interrupted(turn: original, text: Self.partial) {
            fixture.state.selectedSession = fixture.other
            fixture.store.currentSessionID = fixture.other.id
            let next = fixture.state.beginGeneration(sessionID: fixture.other.id, assistantID: fixture.foreign.id)
            fixture.panel.currentAssistantTurn = next
            fixture.panel.currentAssistantMessageID = fixture.foreign.id
            fixture.panel.streamingText = "Foreign live buffer"
            fixture.state.isLoading = true
            foreignTurn = next
        }
        let foreign = try #require(foreignTurn)
        #expect(fixture.phases.phase(for: fixture.primary.id) == .failed(reason: error.localizedDescription))
        #expect(fixture.phases.isActive(foreign))
        #expect(fixture.panel.currentAssistantTurn == foreign && fixture.panel.currentAssistantMessageID == fixture.foreign.id)
        #expect(fixture.panel.streamingText == "Foreign live buffer" && fixture.state.isLoading)
        let own = try #require(fixture.saved(fixture.primary.id, messageID: fixture.assistant.id))
        let untouched = try #require(fixture.saved(fixture.other.id, messageID: fixture.foreign.id))
        #expect(own.content == Self.partial && own.wasInterrupted)
        #expect(untouched.content == "Foreign draft" && !untouched.wasInterrupted && !untouched.isFinished)
        let foreignLive = try #require(fixture.store.messages(in: fixture.other.id).first)
        #expect(foreignLive.content == "Foreign draft" && foreignLive.isStreaming && !foreignLive.wasInterrupted)
        _ = fixture.state.endGeneration(foreign, phase: .cancelled)
        fixture.state.isLoading = false
    }

    @Test("Terminal observer may replace the same assistant; old failure must not clear new loading or buffer")
    func successorKeepsItsPanelBuffer() async throws {
        let fixture = try await Mounted()
        defer { fixture.close() }
        let original = fixture.begin()
        var successor: TurnPhaseCenter.Turn?
        var rowAtFailure: Message?
        #expect(fixture.phases.observeTerminal(for: original) { _ in
            rowAtFailure = fixture.saved(fixture.primary.id, messageID: fixture.assistant.id)
            let next = fixture.state.beginGeneration(sessionID: fixture.primary.id, assistantID: fixture.assistant.id)
            successor = next
            _ = fixture.store.updateLiveAssistantReply(for: next, phases: fixture.phases) { row in
                row.beginRetry(isStreaming: false)
                row.content = "Next attempt"
            }
            fixture.panel.currentAssistantTurn = next
            fixture.panel.currentAssistantMessageID = fixture.assistant.id
            fixture.panel.streamingText = "Next attempt buffer"
            fixture.state.isLoading = true
        })
        _ = try await fixture.interrupted(turn: original, text: Self.partial)
        let next = try #require(successor)
        #expect(rowAtFailure?.content == Self.partial && rowAtFailure?.wasInterrupted == true)
        #expect(fixture.phases.isActive(next))
        #expect(fixture.panel.currentAssistantTurn == next && fixture.panel.currentAssistantMessageID == fixture.assistant.id)
        #expect(fixture.panel.streamingText == "Next attempt buffer" && fixture.state.isLoading)
        let current = try #require(fixture.saved(fixture.primary.id, messageID: fixture.assistant.id))
        #expect(current.content == "Next attempt" && !current.wasInterrupted)
        _ = fixture.state.endGeneration(next, phase: .cancelled)
        fixture.state.isLoading = false
    }
}
#endif
