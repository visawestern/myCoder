#if DEBUG
import AppKit
import Combine
import Foundation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class OrdinaryQualityOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The DEBUG mount intentionally omits the app's outer notification modifiers.
@MainActor
private final class OrdinaryMountedAPIReceiver {
    struct Receipt: Equatable {
        let text: String
        let origin: ComposerSendProvenance?
        let admission: ComposerSendAdmission?
    }

    private let panel: ChatPanelView
    private(set) var receipts: [Receipt] = []

    init(panel: ChatPanelView) { self.panel = panel }

    /// - Input: the original exact environment-scoped API notification.
    /// - Output: an observation of the production handler's synchronous claim result.
    /// - What: forward the unchanged notification to the real mounted panel; never take or complete a claim in the test.
    /// - Dependencies: ChatPanelView.handleAPISendRequest, APISendClaim.
    func receive(_ note: Notification) {
        panel.handleAPISendRequest(note)
        let claim = note.userInfo?["dispatchClaim"] as? APISendClaim
        receipts.append(.init(text: note.userInfo?["message"] as? String ?? "",
                              origin: claim?.provenance, admission: claim?.outcome))
    }
}

/// The mounted native owner, its actual ordinary H05 capture and fake physical
/// transport share the production terminal delivery and internal reviewer.
/// Never opens a real provider, foreground window, or user project.
@MainActor
@Suite("G-A6 actual mounted Ordinary H05 terminal and reviewer", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GUIDANCE_COMPOSER"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedOrdinaryQualityReviewTests {
    private enum Scenario: String, CaseIterable, Sendable {
        case discussion, accepted, staleBefore, stalePlanDuring, staleAtStatusClear
        var prompt: String {
            self == .discussion ? "Давай обсудим идеи дизайна" : "Plan the fix for the Swift code"
        }
        var answer: String { self == .discussion ? "Первый вариант дизайна." : "First, identify the affected module." }
        var profile: TaskGuidanceProfile { self == .discussion ? .brainstorm : .atomicTaskPlanning }
        var expectedReviewCount: Int { self == .discussion || self == .staleBefore ? 0 : 1 }
        var noteExpected: Bool { self == .accepted }
    }

    private struct Fixture {
        let state: AppState
        let store: MessageStore
        let chat: ChatSession
        let foreign: ChatSession
        let probe: MountedOrdinaryPartialFailureProbe
        let panel: ChatPanelView
        let window: OrdinaryQualityOffscreenWindow
    }

    @Test("Exact mounted ordinary H05 → physical request → real terminal → actual reviewer; stale owner retires",
          arguments: Scenario.allCases)
    private func actualReview(scenario: Scenario) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("mounted-ordinary-quality")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-ordinary-partial-fixture-ordinary-quality-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(home: home, defaults: defaults)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let chat = try #require(state.selectedSession)
        let sql = try #require(state.databaseBridge.db.db)
        let plan = try PlanFixture(sql: sql, root: chat.directory)
        let previousKey = NSApp.keyWindow
        let fixture = try await mount(state: state, defaults: defaults, previousKey: previousKey)
        defer {
            fixture.probe.clear()
            fixture.window.orderOut(nil)
            fixture.window.contentView = nil
            fixture.window.close()
            NoStopOrderStore.clear(sessionID: fixture.chat.id)
            _ = QualityGateRoundStore.previousScore(sessionID: fixture.chat.id, depth: 0)
        }
        try await runMountedReview(fixture, plan: plan, scenario: scenario)
        #expect(NSApp.keyWindow === previousKey && !fixture.window.isKeyWindow && !state.serverConnected)
    }

    @Test("Mounted API busy after Stop preserves draft; active context accepts API and host queue without appending",
          arguments: [false, true])
    func mountedAPISendWhileReservationDrainsAfterStop(hasDraft: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("mounted-api-draining-reservation")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-ordinary-partial-fixture-api-held-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) } // best-effort: this synthetic project only.
        let state = try await makeState(home: home, defaults: defaults)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let previousKey = NSApp.keyWindow
        let f = try await mount(state: state, defaults: defaults, previousKey: previousKey)
        defer {
            f.probe.clear()
            f.window.orderOut(nil)
            f.window.contentView = nil
            f.window.close()
        }
        try await verifyHeldMountedAPIAfterStop(f, draft: hasDraft ? "Keep my unsent composer draft" : "")
        #expect(NSApp.keyWindow === previousKey && !f.window.isKeyWindow && !state.serverConnected)
    }

    /// - Input: an isolated actual mounted primary chat with a local loopback-only provider.
    /// - Output: truthful busy response, preserved draft and exact terminal rows while the original token drains.
    /// - What: synthetic previous task retains its real chat reservation across production Stop; no real API provider call
    ///   and no duplicate/resubmitted user request after release.
    /// - Dependencies: WorkspaceChatActivity, actual stopGeneration, real synchronous mounted dispatchAPISend.
    private func verifyHeldMountedAPIAfterStop(_ f: Fixture, draft: String) async throws {
        let database = f.state.databaseBridge.db
        let phases = f.state.environment.turnPhases
        let activity = f.state.environment.workspaceActivity
        let chat = f.chat.id
        // The real view's lightweight DEBUG mount does not install onReceive.
        // Restore just that exact synchronous forwarding using the real mounted handler.
        let receiver = OrdinaryMountedAPIReceiver(panel: f.panel)
        let center = NotificationCenter.default
        let subscription = center.addObserver(forName: .apiSendRequested, object: f.state.environment, queue: nil) { note in
            MainActor.assumeIsolated { receiver.receive(note) }
        }
        defer { center.removeObserver(subscription) }
        let prior = try f.panel.captureSettledOrdinaryPredecessor(sessionID: chat)
        try #require(prior != nil)
        let reservation = try #require(activity.reserve(chat, for: phases))
        defer { activity.release(chat, token: reservation) }
        let original = "Original interrupted synthetic request"
        let user = Message(id: UUID().uuidString, role: .user, content: original,
            parts: MessagePartsBuilder.displayParts(text: original, images: []))
        f.store.append(user, to: chat)
        let turn = f.state.beginGeneration(sessionID: chat, assistantID: UUID().uuidString, awaitingDispatch: true)
        f.panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        let savedReasoning = f.store.updateLiveAssistantReply(for: turn, phases: phases) { row in
            row.reasoning = "SYNTHETIC-STOP-REASONING"
            row.reasoningStartedAt = Date()
        }
        try #require(savedReasoning)
        f.panel.stopGeneration(cancelQueued: true)
        try #require(phases.phase(for: chat) == .cancelled && !f.state.isLoading && !f.state.isCompilingContext)
        try #require(activity.hasReservation(chat, for: phases))
        let before = try database.getMessagesBySession(sessionId: chat)
        try #require(before.count == 2 && before[0].id == user.id && before[1].id == turn.assistantID)
        #expect(before[1].isFinished && before[1].reasoning == "SYNTHETIC-STOP-REASONING")
        #expect(MessageMetadataCodec.decode(before[1].metadata).wasInterrupted)

        f.panel.messageText = draft
        try verifyRefusedHeldAPIRoute(f)
        // Exercise the mounted notification/claim result separately from the
        // new upstream early refusal, using the same already-resolved route.
        let resolved = MyCoderAPIServer.ResolvedSendTarget(chatID: chat, providerID: f.state.selectedProviderID,
                                                         modelID: f.state.effectiveSelectedModel())
        let refused = MyCoderAPIServer.deliver(resolved, message: "Continue once", headless: false, state: f.state)
        guard case .failure(.busy) = refused else {
            // Even a regressing dispatch can only see the isolated loopback fixture. Cancel before yielding.
            _ = f.state.environment.headlessTurns.stop(chat)
            f.panel.stopGeneration(cancelQueued: true)
            Issue.record("Held same-chat mounted API must report busy, not acknowledge a dropped successor")
            return
        }
        try #require(receiver.receipts == [.init(text: "Continue once", origin: .apiHuman, admission: .busy)])
        #expect(f.panel.messageText == draft && f.panel.messageQueue.isEmpty)
        #expect(!f.state.environment.headlessTurns.isRunning(chat))
        let held = try database.getMessagesBySession(sessionId: chat)
        #expect(held.map(\.id) == before.map(\.id) && held.map(\.content) == before.map(\.content))
        #expect(activity.hasReservation(chat, for: phases))

        activity.release(chat, token: reservation)
        let released = try f.panel.captureSettledOrdinaryPredecessor(sessionID: chat)
        #expect(released?.owner == prior?.owner && !activity.hasReservation(chat, for: phases))
        try await Task.sleep(for: .milliseconds(30))
        let after = try database.getMessagesBySession(sessionId: chat)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(f.panel.messageText == draft && f.panel.messageQueue.isEmpty && f.panel.currentTask == nil)
        try verifyQueuedMountedAPIAndHostDuringCompilation(f, draft: draft)
        #expect(receiver.receipts == [
            .init(text: "Continue once", origin: .apiHuman, admission: .busy),
            .init(text: "Synthetic explicit API human queued after release", origin: .apiHuman, admission: .accepted),
            .init(text: "Synthetic host automatic queued after release", origin: .hostAutomatic, admission: .accepted)
        ])
    }

    /// - Input: actual mounted, released fixture with a saved chat and an existing or empty user draft.
    /// - Output: one accepted API-human queue item and one accepted host-generated item in the exact same owner.
    /// - What: preserve legitimate interactive queue admission while compiling; no new human row, receipt or physical request.
    /// - Dependencies: workspace reservation, actual context compilation state, notification claim and MessageQueue.
    private func verifyQueuedMountedAPIAndHostDuringCompilation(_ f: Fixture, draft: String) throws {
        let state = f.state
        let chat = f.chat.id
        let database = state.databaseBridge.db
        let activity = state.environment.workspaceActivity
        let phases = state.environment.turnPhases
        let before = try database.getMessagesBySession(sessionId: chat)
        try #require(f.panel.messageQueue.isEmpty && f.panel.currentTask == nil)
        let reservation = try #require(activity.reserve(chat, for: phases))
        state.beginContextCompilation(sessionID: chat)
        defer {
            // Remove only this synthetic queue before lifting its compilation/reservation gate.
            f.panel.messageQueue.cancelAll()
            state.endContextCompilation(sessionID: chat)
            activity.release(chat, token: reservation)
        }
        try #require(state.isCompilingContext && activity.hasReservation(chat, for: phases))
        let apiText = "Synthetic explicit API human queued after release"
        let automaticText = "Synthetic host automatic queued after release"
        let result = MyCoderAPIServer.dispatchAPISend(appState: state, providerId: state.selectedProviderID,
            modelId: state.effectiveSelectedModel(), chatId: chat, message: apiText, headless: false)
        guard case .success(let accepted) = result,
              accepted.chatID == chat, accepted.receipt == nil,
              !state.environment.headlessTurns.isRunning(chat),
              f.panel.messageQueue.pendingMessages.count == 1 else {
            // Detect a regressing unmounted fallback before any MainActor suspension.
            _ = state.environment.headlessTurns.stop(chat)
            f.panel.stopGeneration(cancelQueued: true)
            throw HeldAPIRegression.unexpectedQueueOutcome
        }
        let hostClaim = APISendClaim(state)
        NotificationCenter.default.post(name: .apiSendRequested, object: state.environment,
            userInfo: ["message": automaticText, "chatId": chat, "dispatchClaim": hostClaim])
        #expect(hostClaim.provenance == .hostAutomatic && hostClaim.outcome == .accepted)
        #expect(!hostClaim.take(state))
        let queued = f.panel.messageQueue.pendingMessages
        #expect(queued.map(\.text) == [apiText, automaticText])
        #expect(queued.count == 2 && Set(queued.map(\.id)).count == 2)
        #expect(queued.allSatisfy { $0.savedChatID == chat && $0.files.isEmpty && $0.images.isEmpty })
        #expect(f.panel.messageText == draft && f.panel.currentTask == nil)
        #expect(!state.environment.headlessTurns.isRunning(chat) && state.isCompilingContext)
        let after = try database.getMessagesBySession(sessionId: chat)
        #expect(after.map(\.id) == before.map(\.id) && after.map(\.content) == before.map(\.content))
    }

    /// - Input: same mounted explicit chat, stopped and still owning its original reservation.
    /// - Output: actual API refusal for both mounted and unattended entry, with no route changes.
    /// - What: a rejected explicit override cannot change the selected model or persisted session route.
    /// - Dependencies: actual dispatchAPISend, configured synthetic models, session records.
    private func verifyRefusedHeldAPIRoute(_ f: Fixture) throws {
        let database = f.state.databaseBridge.db
        let chat = f.chat.id
        let originalProvider = f.state.selectedProviderID
        let originalModel = f.state.selectedModel
        let originalVariant = f.state.selectedVariant
        let originalSelection = f.state.selectedSession?.id
        try #require(originalModel == "synthetic-main")
        let records = try database.getAllSessionsAcrossProjects()
        let original = try #require(records.first { $0.id == chat })
        let phases = f.state.environment.turnPhases
        for loadingForeign in [false, true] {
            // Another same-window chat may be streaming while this exact
            // stopped target still drains. Its active phase/flag is not A's.
            let foreignTurn = loadingForeign ? f.state.beginGeneration(sessionID: f.foreign.id,
                assistantID: UUID().uuidString, awaitingDispatch: true) : nil
            if foreignTurn != nil { f.state.isLoading = true }
            defer {
                if let foreignTurn {
                    _ = f.state.endGeneration(foreignTurn, phase: .cancelled)
                    f.state.isLoading = false
                }
            }
            try #require(phases.phase(for: chat) == .cancelled)
            #expect((phases.phase(for: f.foreign.id)?.isActive == true) == loadingForeign)
            #expect(f.state.isLoading == loadingForeign)
            for headless in [false, true] {
                let result = MyCoderAPIServer.dispatchAPISend(appState: f.state, providerId: originalProvider,
                    modelId: "synthetic-review", chatId: chat, message: "Rejected explicit override", headless: headless)
                guard case .failure(.busy) = result else {
                    _ = f.state.environment.headlessTurns.stop(chat)
                    f.panel.stopGeneration(cancelQueued: true)
                    throw HeldAPIRegression.unexpectedAdmission
                }
                let currentRecords = try database.getAllSessionsAcrossProjects()
                let current = try #require(currentRecords.first { $0.id == chat })
                #expect(current.modelId == original.modelId && current.providerId == original.providerId)
                #expect(f.state.selectedProviderID == originalProvider && f.state.selectedModel == originalModel)
                #expect(f.state.selectedVariant == originalVariant && f.state.selectedSession?.id == originalSelection)
            }
        }
    }

    private enum HeldAPIRegression: Error { case unexpectedAdmission, unexpectedQueueOutcome }

    @Test("Actual legacy terminal delivery admits only its own saved goal owner; missing and foreign selected routes never review",
          arguments: [TurnPhase.finished, .cancelled, .failed(reason: "Synthetic failure")])
    func actualLegacyGoalOwner(phase: TurnPhase) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("mounted-exact-legacy-goal")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-ordinary-partial-fixture-legacy-goal-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(home: home, defaults: defaults)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let previousKey = NSApp.keyWindow
        let f = try await mount(state: state, defaults: defaults, previousKey: previousKey)
        defer {
            f.probe.clear()
            f.window.orderOut(nil)
            f.window.contentView = nil
            f.window.close()
        }
        try await checkLegacyGoalTerminal(f, phase: phase)
        #expect(NSApp.keyWindow === previousKey && !f.window.isKeyWindow)
    }

    private func checkLegacyGoalTerminal(_ f: Fixture, phase: TurnPhase) async throws {
        let saved = try f.panel.captureSettledOrdinaryPredecessor(sessionID: f.chat.id)
        let predecessor = try #require(saved)
        let mode = try #require(f.panel.captureLegacyQualityContextMode(predecessor: predecessor))
        let bridge = ObjectIdentifier(f.state.databaseBridge)
        let agent = f.state.agentMode
        let candidate = ChatCompletionCandidate()
        let noCandidate = f.panel.captureLegacyGoalReviewOwner(candidate, sessionID: f.chat.id, predecessor: predecessor,
            contextMode: mode, agentMode: agent, bridge: bridge)
        #expect(noCandidate == nil)
        f.store.append(.init(id: "legacy-human-" + UUID().uuidString, role: .user, content: "Synthetic task", isFinished: true),
            to: f.chat.id)
        let turn = f.state.beginGeneration(sessionID: f.chat.id, assistantID: UUID().uuidString)
        f.panel.beginAssistantMessage(turn: turn, retry: false, phase: .requesting, contextAssemblyReport: nil)
        let delivered = ChatCompletionCandidate.$current.withValue(candidate) {
            f.panel.commitOpenAIDirectReply(for: turn, terminal: phase) { row in
                row.content = "Synthetic exact terminal"
                row.parts = [.text("Synthetic exact terminal")]
            }
        }
        try #require(delivered)
        let actual = f.panel.captureLegacyGoalReviewOwner(candidate, sessionID: f.chat.id, predecessor: predecessor,
            contextMode: mode, agentMode: agent, bridge: bridge)
        let owner = try #require(actual)
        let lifetime = f.panel.legacyGoalReviewLifetime(owner)
        #expect(owner.terminal.turn == turn && owner.terminal.phase == phase && lifetime.check())
        #expect(owner.contextMode.effectiveMode == .normal && owner.context.chatID == f.chat.id)
        #expect(owner.context.projectPath == f.chat.directory)
        #expect(owner.registryHomeDirectory == f.state.registryHomeDirectory)
        #expect(f.panel.captureLegacyGoalReviewOwner(candidate, sessionID: f.foreign.id, predecessor: predecessor,
            contextMode: mode, agentMode: agent, bridge: bridge) == nil)
        let root = owner.registryHomeDirectory
        let timestamp = Date(timeIntervalSince1970: 20)
        let plan = [UserGoal.PlanItem(title: "Synthetic step", status: .todo)]
        let ownGoal = UserGoal(title: "Synthetic original goal", plan: plan, state: .active, createdAt: timestamp,
            updatedAt: timestamp, projectPath: f.chat.directory, chatID: f.chat.id)
        let foreignGoal = UserGoal(title: "Synthetic foreign goal", plan: plan, state: .active, createdAt: timestamp,
            updatedAt: timestamp, projectPath: f.foreign.directory, chatID: f.foreign.id)
        try GoalStore.save([ownGoal, foreignGoal], homeDirectory: root)
        let failures = GoalCyclePolicy.maxConsecutiveFailures - 1
        if case .failed = phase {
            // The actual failed owner reaches the existing failure-limit pause,
            // never dispatches another provider request in this fixture.
            await f.panel.runGoalVerification(owner: owner, lifetime: lifetime, noProgressCount: failures)
            let stored = GoalStore.load(homeDirectory: root)
            #expect(stored.first(where: { $0.id == ownGoal.id })?.state == .paused)
            #expect(stored.first(where: { $0.id == ownGoal.id })?.lastError == GoalCyclePolicy.stallReason)
            #expect(stored.first(where: { $0.id == foreignGoal.id }) == foreignGoal)
            // Reset only synthetic goal data for the stale selection negative case.
            try GoalStore.save([ownGoal, foreignGoal], homeDirectory: root)
        }
        f.state.selectedSession = f.foreign
        f.store.currentSessionID = f.foreign.id
        f.state.contextMode = .orchestrator
        #expect(f.state.effectiveContextMode == .orchestrator && owner.contextMode.effectiveMode == .normal)
        if phase == .cancelled {
            // Actual same-owner cancelled terminal pauses only A, without model
            // access or borrowing B's selected orchestrator mode.
            try #require(lifetime.check())
            await f.panel.runGoalVerification(owner: owner, lifetime: lifetime, noProgressCount: 0)
            let stored = GoalStore.load(homeDirectory: root)
            #expect(stored.first(where: { $0.id == ownGoal.id })?.state == .paused)
            #expect(stored.first(where: { $0.id == ownGoal.id })?.lastError == GoalCyclePolicy.userStoppedReason)
            #expect(stored.first(where: { $0.id == foreignGoal.id }) == foreignGoal)
        } else {
            #expect(!lifetime.check())
            await f.panel.runGoalVerification(owner: owner, lifetime: lifetime, noProgressCount: failures)
            let stored = GoalStore.load(homeDirectory: root)
            #expect(stored.first(where: { $0.id == ownGoal.id }) == ownGoal)
            #expect(stored.first(where: { $0.id == foreignGoal.id }) == foreignGoal)
            f.state.selectedSession = f.chat
            f.store.currentSessionID = f.chat.id
            #expect(!lifetime.check()) // a measured lost legacy route is sticky even after A/B/A.
        }
    }

    @Test("Actual Serve busy retry reuses the original request and refuses changed selected route without a human",
          arguments: [false, true])
    func actualBusyRetryOwner(changed: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("mounted-exact-busy-retry")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-ordinary-partial-fixture-busy-retry-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(home: home, defaults: defaults)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let previousKey = NSApp.keyWindow
        let f = try await mount(state: state, defaults: defaults, previousKey: previousKey)
        defer {
            f.probe.clear()
            f.window.orderOut(nil)
            f.window.contentView = nil
            f.window.close()
        }
        let priorProvider = state.selectedProviderID
        let priorModel = state.selectedModel
        let provider = "synthetic-serve-" + UUID().uuidString
        let model = "synthetic-serve-model"
        state.serverProviders = [.init(id: provider, name: "Fixture", models: [model: .init(id: model)])]
        state.serverConnected = true
        state.selectedProviderID = provider
        state.selectedModel = model
        defer { state.serverConnected = false }
        try await exerciseBusyRetry(f, changed: changed, alternativeProvider: priorProvider, alternativeModel: priorModel)
        #expect(NSApp.keyWindow === previousKey && !f.window.isKeyWindow)
    }

    private func exerciseBusyRetry(_ f: Fixture, changed: Bool, alternativeProvider: String,
                                   alternativeModel: String) async throws {
        let text = "Synthetic exact original user"
        let captured = try f.panel.captureSettledOrdinaryPredecessor(sessionID: f.chat.id)
        let scope = try #require(captured)
        let browser = f.state.webBrowserCast
        let priorPanel = browser.config
        defer { browser.activate(priorPanel) }
        let original = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id,
            providerName: "Fixture browser", projectID: scope.owner.storedProjectID, chatID: f.chat.id, tabID: UUID())
        try #require(browser.activate(original))
        let sibling = try #require(browser.newTab(for: original))
        let result = await f.panel.prepareDirectSendTurn(text: text, files: [], images: [], agentModeOverride: nil,
            retryPlan: nil, existingUserMessageID: nil, explicitSessionID: f.chat.id, capturedPredecessor: scope)
        let prepared = try #require(result)
        try #require(prepared.capturedRoute.route == .mimoServe)
        let source = try #require(prepared.legacyServeSource)
        let originalBrowserTab = try #require(prepared.capturedBrowserTab)
        #expect(originalBrowserTab.tabID == original.tabID)
        let turn = f.state.beginGeneration(sessionID: f.chat.id, assistantID: prepared.assistantID)
        f.panel.beginAssistantMessage(turn: turn, retry: false, phase: .requesting, contextAssemblyReport: nil)
        let storedOwner = try #require(prepared.legacyServeStoredOwner)
        let owner = LegacyServeRetryOwner(source: source, scope: scope, storedOwner: storedOwner, turn: turn)
        try #require(owner.selectionCurrent(f.panel, agentModeOverride: nil))
        let sourceUser = try #require(prepared.appendedUserMessageID)
        let candidate = ChatCompletionCandidate()
        var aborts = 0
        var waits = 0
        var retries = 0
        let foreign = Message(id: prepared.assistantID, role: .assistant, content: "Synthetic foreign same ID",
                              isFinished: true)
        let ports = LegacyServeRetryIO(abort: { client, id in
            #expect(client === source.client && id == f.chat.id)
            aborts += 1
        }, wait: {
            waits += 1
            #expect(browser.activate(sibling))
            #expect(browser.config?.tabID == sibling.tabID)
            if changed {
                f.state.selectedSession = f.foreign
                f.store.currentSessionID = f.foreign.id
                f.state.selectedProviderID = alternativeProvider
                f.state.selectedModel = alternativeModel
                var feed = f.store.feeds[f.foreign.id] ?? MessageStore.SessionFeed()
                feed.messages = [foreign]
                f.store.feeds[f.foreign.id] = feed
            }
        }, submit: { plan, retained in
            retries += 1
            #expect(!changed && retained === owner && LegacyServeRetryOwner.current === owner)
            #expect(plan.retryCount == 1 && plan.sessionID == f.chat.id
                && plan.assistantMessageID == prepared.assistantID && plan.messageID == prepared.messageID)
            let retry = await f.panel.prepareDirectSendTurn(text: text, files: [], images: [], agentModeOverride: nil,
                retryPlan: plan, existingUserMessageID: nil, explicitSessionID: f.chat.id, capturedPredecessor: scope)
            guard let retry else { Issue.record("Same exact Serve retry did not reach production preparation"); return }
            #expect(retry.capturedRoute.route == .mimoServe && retry.appendedUserMessageID == nil)
            #expect(retry.assistantID == prepared.assistantID && retry.messageID == prepared.messageID)
            #expect(retry.sendOptions == prepared.sendOptions && retry.capturedParameters == prepared.capturedParameters)
            #expect(retry.capturedBrowserTab == originalBrowserTab)
            #expect(retry.capturedBrowserTab?.tabID != browser.config?.tabID)
            #expect(browser.bridge == nil && !browser.isCasting)
            let successor = f.state.beginGeneration(sessionID: f.chat.id, assistantID: retry.assistantID, continuing: turn)
            f.panel.beginAssistantMessage(turn: successor, retry: true, phase: .requesting, contextAssemblyReport: nil)
            let delivered = f.panel.commitOpenAIDirectReply(for: successor, terminal: .finished) {
                $0.content = "Synthetic same-owner retry completion"
                $0.parts = [.text("Synthetic same-owner retry completion")]
            }
            #expect(delivered)
        })
        await ChatCompletionCandidate.$current.withValue(candidate) {
            await f.panel.handleDirectSendError(MimoServeError.sessionBusy, assistantID: prepared.assistantID,
                retryCount: 0, turn: turn, sendSessionID: f.chat.id, selectedID: f.chat.id, messageID: prepared.messageID,
                text: text, files: [], images: [], agentModeOverride: nil, route: .mimoServe,
                legacyServeOwner: owner, retryIO: ports)
        }
        #expect(aborts == 1 && waits == 1 && retries == (changed ? 0 : 1))
        let snapshot = try f.state.databaseBridge.db.readOrdinaryStoredHistory(owner: scope.owner,
            expectedStorage: scope.storage, includeOrdinaryWireLedger: true)
        let humans = snapshot.entries.filter { $0.record.role == "user" }
        #expect(humans.count == 1 && humans.first?.record.id == sourceUser && humans.first?.record.content == text)
        #expect(snapshot.entries.filter { $0.record.role == "assistant" }.count == 1)
        #expect(snapshot.recordedTurns.isEmpty && candidate.dispatchedGuidance == nil)
        #expect(try f.state.databaseBridge.db.getMessagesBySession(sessionId: f.foreign.id).isEmpty)
        if changed {
            #expect(f.store.messages(in: f.foreign.id).map { $0.content } == [foreign.content])
            #expect(candidate.goalSettlement == nil)
            guard case .failed? = f.state.environment.turnPhases.phase(for: f.chat.id) else {
                Issue.record("Retired background busy turn did not close"); return
            }
        } else {
            #expect(f.state.environment.turnPhases.phase(for: f.chat.id) == .finished)
        }
    }

    @Test("Actual legacy automatic goal follow-on is local host text, never a genuine guidance receipt")
    func actualLegacyGoalFollowOnWithoutHumanReceipt() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("mounted-exact-goal-generated-follow-on")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-ordinary-partial-fixture-goal-follow-on-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(home: home, defaults: defaults)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let previousKey = NSApp.keyWindow
        let f = try await mount(state: state, defaults: defaults, previousKey: previousKey)
        defer {
            f.probe.clear()
            f.window.orderOut(nil)
            f.window.contentView = nil
            f.window.close()
        }
        // Explicitly remove every actual route before the follow-on. Its real
        // sendDirectly path may record a local rejected legacy display row,
        // but this fixture cannot make a physical provider request.
        defaults.removeObject(forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = "unavailable-fixture-" + UUID().uuidString
        try #require(state.localProviderIDs.isEmpty && state.customProviders.isEmpty
            && state.serverProviders.isEmpty && !state.serverConnected)
        try #require(SendReadinessLogic.connectionValidationError(serverConnected: state.serverConnected,
            selectedProviderID: state.selectedProviderID, customProviders: state.customProviders,
            localProviderIDs: state.localProviderIDs, serverProviderIDs: []) != nil)
        try await exerciseLegacyGoalFollowOn(f)
        #expect(NSApp.keyWindow === previousKey && !f.window.isKeyWindow)
    }

    private func exerciseLegacyGoalFollowOn(_ f: Fixture) async throws {
        let saved = try f.panel.captureSettledOrdinaryPredecessor(sessionID: f.chat.id)
        let predecessor = try #require(saved)
        let mode = try #require(f.panel.captureLegacyQualityContextMode(predecessor: predecessor))
        let candidate = ChatCompletionCandidate()
        let original = "Original synthetic human"
        f.store.append(.init(id: UUID().uuidString, role: .user, content: original, isFinished: true), to: f.chat.id)
        let turn = f.state.beginGeneration(sessionID: f.chat.id, assistantID: UUID().uuidString)
        f.panel.beginAssistantMessage(turn: turn, retry: false, phase: .requesting, contextAssemblyReport: nil)
        let delivered = ChatCompletionCandidate.$current.withValue(candidate) {
            f.panel.commitOpenAIDirectReply(for: turn, terminal: .failed(reason: "Synthetic transport failure")) {
                $0.content = "Synthetic transport failure"
                $0.parts = [.text("Synthetic transport failure")]
            }
        }
        try #require(delivered)
        let owner = try #require(f.panel.captureLegacyGoalReviewOwner(candidate, sessionID: f.chat.id,
            predecessor: predecessor, contextMode: mode, agentMode: f.state.agentMode,
            bridge: ObjectIdentifier(f.state.databaseBridge)))
        let lifetime = f.panel.legacyGoalReviewLifetime(owner)
        let goal = UserGoal(title: "Synthetic goal", plan: [.init(title: "Next", status: .todo)], state: .active,
            projectPath: f.chat.directory, chatID: f.chat.id)
        try GoalStore.save([goal], homeDirectory: owner.registryHomeDirectory)
        try #require(lifetime.check())
        await f.panel.runGoalVerification(owner: owner, lifetime: lifetime, noProgressCount: 0)
        let snapshot = try f.state.databaseBridge.db.readOrdinaryStoredHistory(owner: predecessor.owner,
            expectedStorage: predecessor.storage, includeOrdinaryWireLedger: true)
        let humans = snapshot.entries.filter { $0.record.role == "user" }
        let expected = GoalVerificationPromptBuilder.continuationMessage(language: f.state.appLanguage)
        // Legacy local compatibility still presents host-generated text as
        // role=user. It is not a browser/composer/API human proof, no H05 or
        // point receipt, no second physical request and no guidance lineage.
        #expect(humans.map { $0.record.content } == [original, expected])
        let followOn = try #require(humans.last)
        #expect(MessageMetadataCodec.decode(followOn.record.metadata).sendInfo == nil)
        #expect(f.store.messages(in: f.chat.id).last(where: { $0.id == followOn.record.id })?.sendInfo == nil)
        #expect(snapshot.recordedTurns.isEmpty && snapshot.rejectedRecordedTurns.isEmpty)
        #expect(candidate.dispatchedGuidance == nil && !lifetime.check())
        #expect(try f.state.databaseBridge.db.getMessagesBySession(sessionId: f.foreign.id).isEmpty)
        #expect(f.state.environment.turnPhases.turn(for: f.chat.id) == turn)
    }

    private func makeState(home: URL, defaults: TestDefaults) async throws -> AppState {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: home)
        let env = AppEnvironment(completionSound: CompletionSoundPlayer(playSound: {}),
                                 internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                 workspaceServices: WorkspaceSharedServices(database: database), requestDiagnostics: .disabled)
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: env,
            uiServices: AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil }))))
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        state.setLanguage(.english)
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let pathURL = home.appendingPathComponent("synthetic-project", isDirectory: true)
        try FileManager.default.createDirectory(at: pathURL, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let path = ChatSession.normalizedPath(pathURL.path)
        let registered = ProjectRegistryEntry(path: path)
        let workspace = Workspace(id: path, name: "Synthetic ordinary review project", path: path)
        try database.insertProject(id: path, name: workspace.name, path: path)
        state.projectRegistryEntries = [registered]
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        let sessions = ["A", "B"].map { label in
            ChatSession(id: "ordinary-review-" + label + "-" + UUID().uuidString, title: label, directory: path,
                        contextModeRaw: ContextMode.normal.rawValue)
        }
        for chat in sessions {
            try database.insertSession(id: chat.id, projectId: path, title: chat.title, directory: path)
        }
        state.sessions = sessions
        state.selectedSession = sessions[0]
        let provider = LocalProviderConfig(id: "ordinary-review-" + UUID().uuidString, kind: .strata,
            host: "127.0.0.1", port: 1, models: ["synthetic-main", "synthetic-review"])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = provider.id
        state.selectedModel = provider.models[0]
        state.agentMode = .plan
        env.internalModels.replaceAll([InternalModelRef(providerID: provider.id, modelID: provider.models[1])])
        state.contextMode = .normal
        state.modelRoutingConfiguration = .init(mode: .single)
        try #require(state.effectiveContextMode == .normal && state.appLanguage == .english)
        return state
    }

    private func mount(state: AppState, defaults: TestDefaults, previousKey: NSWindow?) async throws -> Fixture {
        let chat = try #require(state.selectedSession)
        let foreign = try #require(state.sessions.first(where: { $0.id != chat.id }))
        let bridge = state.databaseBridge
        let store = MessageStore(bridge: bridge, historyTurnPhases: state.environment.turnPhases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge,
                                                       defaults: defaults, sessionID: chat.id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let scene = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: scene, primaryBacking: state.layout)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: scene, bridge: bridge,
            initial: state.workspaceSceneBackendSelection)
        let content = candidate.environment(visibility).environment(selection)
            .environment(\.passiveTextPoolOwnerID, scene).environmentObject(state)
            .environment(state.environment).environment(state.uiServices).defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map { $0.frame }
        let frame = NSRect(x: (screens.map { $0.minX }.min() ?? 0) - 1600,
            y: (screens.map { $0.minY }.min() ?? 0) - 1200, width: 800, height: 540)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let window = OrdinaryQualityOffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        var retained = false
        defer {
            if !retained {
                probe.clear()
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
        }
        for _ in 0..<120 {
            if probe.isReady, visibility.livePresentationID != nil { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(visibility.isPrimaryBacked && visibility.livePresentationID != nil)
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0
            && NSApp.keyWindow === previousKey && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        let panel = try #require(probe.takeOnce())
        try #require(panel.commandPresentationOwner() != nil)
        retained = true
        return .init(state: state, store: store, chat: chat, foreign: foreign, probe: probe, panel: panel, window: window)
    }

    /// Exact isolated namespace projection; no implicit project manager or external DB.
    private final class PlanFixture {
        let sql: Connection
        let nodes: String

        init(sql: Connection, root: String) throws {
            self.sql = sql
            let revisions = ProjectTableNamespace.tableName(projectID: root, base: "spec_tz_revisions")
            nodes = ProjectTableNamespace.tableName(projectID: root, base: "spec_nodes")
            let edges = ProjectTableNamespace.tableName(projectID: root, base: "spec_edges")
            try sql.run("""
                CREATE TABLE \(revisions)(id TEXT PRIMARY KEY,project_id TEXT NOT NULL,version INTEGER NOT NULL,
                  content_markdown TEXT NOT NULL,summary TEXT,source TEXT NOT NULL,parent_revision_id TEXT,created_at INTEGER NOT NULL)
                """)
            try sql.run("""
                CREATE TABLE \(nodes)(id TEXT PRIMARY KEY,project_id TEXT NOT NULL,revision_id TEXT NOT NULL,
                  external_key TEXT NOT NULL,title TEXT NOT NULL,description TEXT NOT NULL,kind TEXT NOT NULL,status TEXT NOT NULL,
                  sort_order INTEGER NOT NULL,acceptance_criteria TEXT,created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL)
                """)
            try sql.run("""
                CREATE TABLE \(edges)(id TEXT PRIMARY KEY,project_id TEXT NOT NULL,from_node_id TEXT NOT NULL,
                  to_node_id TEXT NOT NULL,kind TEXT NOT NULL,created_at INTEGER NOT NULL)
                """)
            try sql.run("INSERT INTO \(revisions)(id,project_id,version,content_markdown,source,created_at) VALUES('rev',?,1,'Plan','fixture',1)", root)
            try sql.run("""
                INSERT INTO \(nodes)(id,project_id,revision_id,external_key,title,description,kind,status,
                  sort_order,acceptance_criteria,created_at,updated_at)
                VALUES('node',?,'rev','P01','Check Swift regression','Fixture task','task','pending',1,?,1,1)
                """, root, #"["Define the regression test"]"#)
        }

        func restoreAfterEdit() throws {
            try sql.run("UPDATE \(nodes) SET status='running' WHERE id='node'")
            try sql.run("UPDATE \(nodes) SET status='pending' WHERE id='node'")
        }
    }

    private struct Bound {
        let predecessor: OrdinaryStoredHistoryScope
        let contextMode: CompletedQualityReviewGuard.ContextModeReceipt
        let turn: TurnPhaseCenter.Turn
        let host: OrdinaryTaskGuidanceHostInput
        let history: PreparedOrdinaryDirectHistory
        let request: TurnRequest
        let primary: RotationTarget
    }

    private func bind(_ f: Fixture, prompt: String) async throws -> Bound {
        let panel = f.panel
        let captured = try panel.captureSettledOrdinaryPredecessor(sessionID: f.chat.id)
        let predecessor = try #require(captured)
        let contextMode = try #require(panel.captureLegacyQualityContextMode(predecessor: predecessor))
        let provisional = try #require(panel.captureComposerTaskGuidance(predecessor: predecessor,
            prompt: prompt, files: [], images: []))
        let preparedResult = await panel.prepareDirectSendTurn(text: prompt, files: [], images: [],
            agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil,
            explicitSessionID: f.chat.id, capturedPredecessor: predecessor, composerGuidance: provisional)
        let prepared = try #require(preparedResult)
        let human = try #require(prepared.appendedUserMessageID)
        let primary = try #require(prepared.capturedRoute.primary)
        let legacy = TurnDelivery.build(route: prepared.capturedRoute.route, userRules: "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode,
            homeDirectory: f.state.registryHomeDirectory, message: prompt, archive: .disabled,
            contextMode: .normal, capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        let context = SendContextPreparationLogic.prepare(message: prompt, records: [],
            projectPath: prepared.capturedProjectRoot, isEnabled: false)
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let host = try #require(panel.makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: prompt,
            preparation: context, instruction: legacy, initialPlainComposer: true,
            capturedDate: Date(timeIntervalSince1970: 0), timeZone: utc, finishReport: { _, _ in nil }))
        f.store.update(id: human, in: f.chat.id) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: [])
                + SendContextPreparationLogic.contextParts(context)
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
        }
        let phases = f.state.environment.turnPhases
        let turn = f.state.beginGeneration(sessionID: f.chat.id, assistantID: prepared.assistantID, awaitingDispatch: true)
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        guard case .ordinary(let admission) = prepared.directHistoryAdmission(rawText: prompt, warning: nil) else {
            throw DirectRouteInvalidated()
        }
        let schemas = legacy.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: primary.model, providerID: primary.providerID,
            providers: f.state.serverProviders, customProviders: f.state.customProviders))
        let directParts = MessagePartsBuilder.build(text: context.modelText, files: [], images: [])
            .compactMap(\.openAICompatible)
        let history = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn,
            modelText: context.modelText, directParts: directParts, system: legacy.text,
            dialect: schemas == nil ? .text : .native, bridge: f.state.databaseBridge, store: f.store, phases: phases,
            expectedScope: predecessor, resolveGuidance: { snapshot in
                try host.resolve(panel: panel, primary: primary, snapshot: snapshot, turn: turn, phases: phases,
                                 instruction: legacy, nativeTools: schemas)
            })
        let final = try #require(history.taskGuidance)
        #expect(history.systemPrompt == final.instruction.text)
        #expect(history.systemPrompt.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(history.messages.last?.content == prompt)
        let request = TurnRequest(messages: history.messages, model: primary.model, tools: schemas,
            toolMessageStyle: schemas == nil ? .text : .native)
        return .init(predecessor: predecessor, contextMode: contextMode, turn: turn, host: host,
                     history: history, request: request, primary: primary)
    }

    @MainActor private final class PhysicalProbe {
        let fixture: Fixture
        let bound: Bound
        let fence = OrdinaryTaskGuidanceDispatchFence()
        let candidate = ChatCompletionCandidate()
        var count = 0
        var answer = ""
        init(_ fixture: Fixture, _ bound: Bound) { self.fixture = fixture; self.bound = bound }

        func authorize(_ actual: TurnRequest) throws {
            #expect(actual.messages == bound.request.messages && actual.tools == bound.request.tools)
            let state = fixture.state
            let phase = state.environment.turnPhases
            try DirectRequestDispatch.validate(bound.primary, custom: state.customProviders,
                local: LocalProviderLogic.load(defaults: state.defaults))
            try bound.history.admitDispatch(store: fixture.store, phases: phase)
            try fence.authorize(bound.host, panel: fixture.panel, primary: bound.primary, target: bound.primary)
            count += 1
        }

        func receive(_ event: TurnEvent) {
            let phases = fixture.state.environment.turnPhases
            if case .requestStarted = event {
                fence.observeRequestStarted(turn: bound.turn, phases: phases,
                    prepared: bound.history, store: fixture.store)
                candidate.observeDispatchedGuidance(plan: bound.host.provisional.plan, prepared: bound.history,
                    turn: bound.turn, phases: phases, store: fixture.store)
            }
            if case .finished = event { return }
            guard phases.receive(event, for: bound.turn) else { return }
            if case .text(let text) = event {
                answer = text
                _ = fixture.store.updateLiveAssistantReply(for: bound.turn, phases: phases) { $0.content = text }
            }
        }
    }

    private struct FakeOrdinaryTransport: ChatTransport {
        let probe: PhysicalProbe
        let answer: String
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            try await probe.authorize(request)
            return AsyncThrowingStream { out in
                out.yield(.requestStarted)
                out.yield(.text(answer))
                out.yield(.finish(reason: "stop"))
                out.finish()
            }
        }
    }

    private struct NoTools: TurnToolExecuting, TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            Issue.record("Fixture must not approve a tool")
            return .deny(reason: "Synthetic fixture")
        }
        func execute(_ call: WebToolCall) async -> String {
            Issue.record("Fixture must not execute a tool")
            return "Denied"
        }
    }

    private func complete(_ f: Fixture, bound: Bound, scenario: Scenario) async throws -> ChatCompletionCandidate {
        let probe = PhysicalProbe(f, bound)
        let noTools = NoTools()
        let engine = TurnEngine(transport: FakeOrdinaryTransport(probe: probe, answer: scenario.answer),
                                executor: noTools, approvals: noTools)
        let completed = try await engine.run(bound.request, historyCapture: bound.history.capture) { event in
            await probe.receive(event)
        }
        try #require(completed == .finalAnswer && probe.count == 1 && probe.answer == scenario.answer)
        let phases = f.state.environment.turnPhases
        try #require(phases.committedOrdinaryTerminalState(for: bound.turn) == .completed)
        let saved = f.panel.commitOpenAIDirectReply(for: bound.turn, terminal: .finished) { row in
            row.content = probe.answer
            row.parts = f.panel.mergedDisplayParts(existing: row.parts, into: [.text(probe.answer)])
        }
        try #require(saved)
        f.store.unbindOrdinaryWirePresentation(bound.history.binding)
        ChatCompletionCandidate.$current.withValue(probe.candidate) { f.panel.recordCompletion(bound.turn) }
        try #require(probe.candidate.turn == bound.turn && phases.phase(for: f.chat.id) == .finished)
        return probe.candidate
    }

    @MainActor private final class ReviewerProbe {
        var count = 0
        let fixture: Fixture
        let plan: PlanFixture
        let scenario: Scenario
        init(_ fixture: Fixture, _ plan: PlanFixture, _ scenario: Scenario) {
            self.fixture = fixture; self.plan = plan; self.scenario = scenario
        }

        func complete(_ request: SpecCompletionRequest) throws -> String {
            count += 1
            #expect(request.messages.map { $0.role } == ["system", "user"])
            let system = request.messages.first?.content ?? ""
            let user = request.messages.last?.content ?? ""
            #expect(system.contains("Captured review profile: atomic-task-planning"))
            #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
            #expect(system.contains("Do not demand implementation when the requested deliverable is a design or plan."))
            #expect(user.contains("LATEST GENUINE HUMAN REQUEST (answer language):\n" + scenario.prompt))
            #expect(user.contains("Check Swift regression") && user.contains(scenario.answer))
            if scenario == .stalePlanDuring { try plan.restoreAfterEdit() }
            if scenario == .staleAtStatusClear {
                fixture.state.environment.console.store.setStatus(sessionID: fixture.chat.id, "Reviewing ordinary fixture")
            }
            return #"{"score":30,"findings":[],"missing":["Define the regression test"],"requiresUser":false,"reason":"The requested plan is incomplete."}"#
        }
    }

    private func runMountedReview(_ f: Fixture, plan: PlanFixture, scenario: Scenario) async throws {
        let bound = try await bind(f, prompt: scenario.prompt)
        defer {
            f.store.unbindOrdinaryWirePresentation(bound.history.binding)
            _ = f.state.endGeneration(bound.turn, phase: .cancelled)
        }
        let candidate = try await complete(f, bound: bound, scenario: scenario)
        let original = try f.state.databaseBridge.db.readOrdinaryStoredHistory(owner: bound.predecessor.owner,
            expectedStorage: bound.predecessor.storage, includeOrdinaryWireLedger: true)
        #expect(original.recordedTurns.count == 1 && original.rejectedRecordedTurns.isEmpty)
        #expect(original.recordedTurns.first?.turn.state == .completed)
        #expect(original.recordedTurns.first?.turn.owner.attemptID == bound.turn.ordinaryWireAttemptID)
        guard case .retained(let typed)? = candidate.dispatchedGuidance else {
            Issue.record("Actual ordinary completion did not retain typed guidance")
            return
        }
        let agent = bound.host.provisional.authored.pending.scope.agentMode
        let source = LegacyQualityReviewOwner(turn: bound.turn, predecessor: bound.predecessor,
            contextMode: bound.contextMode, agentMode: agent,
            bridge: ObjectIdentifier(f.state.databaseBridge), dispatchedGuidance: typed)
        let observed = try #require(f.panel.legacyQualityReviewObservation(owner: source, sessionID: f.chat.id, request: scenario.prompt))
        #expect(observed.capturedReview?.receipt.recommendation.recommendedProfile == scenario.profile)
        #expect(observed.planItems.map { $0.id } == (scenario == .discussion ? [] : ["P01"]))
        #expect((observed.planSourceIdentity == nil) == (scenario == .discussion))
        let probe = ReviewerProbe(f, plan, scenario)
        let model = try #require(f.state.environment.internalModels.models.first)
        let expectedProvider = model.providerID
        let expectedModel = model.modelID
        let transport = OwnedQualityReviewTransport(routeResolver: { ref in
            #expect(ref.providerID == expectedProvider && ref.modelID == expectedModel)
            return .openAICompatible(baseURL: "https://review-fixture.invalid/v1", apiKey: nil,
                model: expectedModel, providerID: expectedProvider)
        }, completer: { request in try await probe.complete(request) })
        NoStopOrderStore.setOrdered(sessionID: f.chat.id)
        if scenario == .staleBefore {
            let humanID = try #require(String(data: typed.humanID, encoding: .utf8))
            try plan.sql.run("UPDATE messages SET content='Changed authored input' WHERE id=?", humanID)
        }
        var observedClear = false
        let logObservation = f.state.environment.console.store.$statusBySession.sink { statuses in
            MainActor.assumeIsolated {
                if scenario == .staleAtStatusClear, probe.count == 1,
                   statuses[f.chat.id] == nil, !observedClear {
                    observedClear = true
                    do { try plan.restoreAfterEdit() } catch { Issue.record("Test plan mutation failed: \(error)") }
                }
            }
        }
        defer { logObservation.cancel() }
        let chainHeld = await f.panel.runAnswerQualityGate(sessionID: f.chat.id, request: scenario.prompt, depth: 0,
            completedTurn: candidate.turn, predecessor: bound.predecessor, contextMode: bound.contextMode,
            agentMode: agent, bridge: ObjectIdentifier(f.state.databaseBridge), dispatchedGuidance: candidate.dispatchedGuidance,
            reviewTransport: transport)
        #expect(probe.count == scenario.expectedReviewCount)
        #expect(observedClear == (scenario == .staleAtStatusClear))
        #expect(chainHeld == (scenario != .discussion))
        let snapshot = try f.state.databaseBridge.db.readOrdinaryStoredHistory(owner: bound.predecessor.owner,
            expectedStorage: bound.predecessor.storage, includeOrdinaryWireLedger: true)
        let completed = snapshot.recordedTurns.filter { $0.isCurrent && $0.turn.state == .completed }
        if scenario == .staleBefore {
            #expect(completed.isEmpty)
            #expect(snapshot.rejectedRecordedTurns.count == 1)
            #expect(snapshot.rejectedRecordedTurns.first?.attemptID == bound.turn.ordinaryWireAttemptID)
            #expect(snapshot.rejectedRecordedTurns.first?.state == .completed)
        } else {
            #expect(completed.count == 1 && completed.first?.turn.owner.attemptID == bound.turn.ordinaryWireAttemptID)
            #expect(snapshot.rejectedRecordedTurns.isEmpty)
        }
        #expect(snapshot.entries.filter { $0.record.role == "user" }.map { $0.record.content } ==
            [scenario == .staleBefore ? "Changed authored input" : scenario.prompt])
        #expect(snapshot.entries.filter { $0.record.role == "assistant" }.map { $0.record.content } == [scenario.answer])
        let notes = snapshot.entries.filter { $0.record.role == "system" && $0.record.content.contains("Quality review:") }
        #expect(notes.count == (scenario.noteExpected ? 1 : 0))
        if scenario.noteExpected { #expect(notes.first?.record.content.contains("Follow-up proposed, not dispatched.") == true) }
        #expect(try f.state.databaseBridge.db.getMessagesBySession(sessionId: f.foreign.id).isEmpty)
    }
}
#endif
