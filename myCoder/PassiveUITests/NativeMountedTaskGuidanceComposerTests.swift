#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class TaskGuidanceComposerOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The actual installed composer and direct preparation, with no new
/// production hook. The final-host test binds an in-memory assistant shell and compares
/// the real projected body through an isolated physical fake HTTP encoder.
@MainActor
@Suite("Mounted initial composer guidance intake and exact saved authorship", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GUIDANCE_COMPOSER"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedTaskGuidanceComposerTests {
    private enum Mutation: Equatable, Sendable, CaseIterable {
        case none, returnedChat, model, agentMode
    }

    @Test("Real primary native scene observes exact saved standalone or project user on the actual preparation path",
          arguments: [false, true])
    func actualInitialSavedHuman(standalone: Bool) async throws {
        try await exercise(standalone: standalone, mutation: .none)
    }

    @Test("Mounted host-generated automatic prompt cannot mint a genuine task guidance receipt",
          arguments: [ContextMode.normal, .pointContext, .orchestrator])
    func actualHostAutomaticGuidanceOrigin(mode: ContextMode) async throws {
        try await exercise(standalone: false, mutation: .none, contextMode: mode, hostAutomaticOrigin: true)
    }

    @Test("Native composer capture cannot revive after chat A→B→A, a different model or changed agent mode",
          arguments: [Mutation.returnedChat, .model, .agentMode])
    private func revisedSelection(mutation: Mutation) async throws {
        try await exercise(standalone: true, mutation: mutation)
    }

    @Test("Mounted standalone/project ordinary host binds the final discussion profile and refuses a changed model before POST",
          arguments: [true, false])
    func actualBoundOrdinaryHost(standalone: Bool) async throws {
        try await exercise(standalone: standalone, mutation: .none, verifyFinalHost: true)
    }

    @Test("Point guidance preflight excludes valid GA1 owners not representable by the point persistence writer")
    func pointPreflightOwnerShape() {
        let marker = ChatSession.standaloneProjectKey
        #expect(PointTaskGuidancePreflight.supportsStoredOwner(.init(sessionID: "fixture", storedProjectID: marker,
            storedDirectory: marker)))
        #expect(!PointTaskGuidancePreflight.supportsStoredOwner(.init(sessionID: "fixture", storedProjectID: marker,
            storedDirectory: "")))
        #expect(PointTaskGuidancePreflight.supportsStoredOwner(.init(sessionID: "fixture", storedProjectID: "/synthetic/project",
            storedDirectory: "/synthetic/project")))
        #expect(!PointTaskGuidancePreflight.supportsStoredOwner(.init(sessionID: "fixture", storedProjectID: "project-id",
            storedDirectory: "/synthetic/project")))
        #expect(!PointTaskGuidancePreflight.supportsStoredOwner(.init(sessionID: "fixture", storedProjectID: "/synthetic/e\u{0301}",
            storedDirectory: "/synthetic/é")))
    }

    @Test("Explicit orchestrator goal and continuation keep their existing non-guided orchestration")
    func pointPreflightPreservesGoalIntent() {
        #expect(!PointTaskGuidancePreflight.supportsPrompt(mode: .orchestrator, prompt: "Goal: build the fixture"))
        #expect(!PointTaskGuidancePreflight.supportsPrompt(mode: .orchestrator, prompt: "Поставь цель: синтетический тест"))
        #expect(!PointTaskGuidancePreflight.supportsPrompt(mode: .pointContext, prompt: "continue"))
        #expect(PointTaskGuidancePreflight.supportsPrompt(mode: .orchestrator, prompt: "Brainstorm possibilities"))
    }

    @Test("Mounted saved project point/orchestrator freezes final English guidance before compiler and binds exact persisted suffix",
          arguments: [ContextMode.pointContext, .orchestrator])
    func actualBoundPointHost(mode: ContextMode) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true, contextMode: mode)
    }

    @Test("Mounted actual guided wire keeps canonical English, exact owner rules and source/user bytes across UI languages",
          arguments: ContextMode.allCases, CanonicalGuidanceLanguageScenario.allCases)
    func actualCanonicalGuidanceLanguage(mode: ContextMode, scenario: CanonicalGuidanceLanguageScenario) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                           contextMode: mode, languageScenario: scenario)
    }

    private enum LegacyEngineering: CaseIterable, Equatable, Sendable {
        case neutral, mixedResearch
        var prompt: String {
            switch self {
            case .neutral: "Could you change the Swift code to expose this profile?"
            case .mixedResearch: "Investigate the Swift parser and fix the bug"
            }
        }
        var profile: TaskGuidanceProfile { self == .neutral ? .conversation : .research }
    }

    @Test("Project guidance preserves a specific code change for neutral or mixed discussion requests",
          arguments: [ContextMode.normal, .pointContext, .orchestrator])
    func projectEngineeringPreservesLegacy(mode: ContextMode) async throws {
        for scenario in LegacyEngineering.allCases {
            try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                               contextMode: mode, legacyEngineering: scenario)
        }
    }

    private enum GuidedEngineering: CaseIterable, Equatable, Sendable {
        case implementation, repair, testing, architecture, architectureRussian, architectureThai, atomicPlan
        var prompt: String {
            switch self {
            case .implementation: "Implement a Swift API"
            case .repair: "Fix the Swift parser defect"
            case .testing: "Add tests for the Swift API"
            case .architecture: "Create a new SaaS"
            case .architectureRussian: "Создай новый SaaS"
            case .architectureThai: "ช่วยสร้างSaaSใหม่"
            case .atomicPlan: "Plan the fix for the Swift code"
            }
        }
        var mode: AgentMode { [.implementation, .repair, .testing].contains(self) ? .build : .plan }
        var profile: TaskGuidanceProfile {
            switch self {
            case .implementation: .implementation
            case .repair: .repair
            case .testing: .testing
            case .architecture, .architectureRussian, .architectureThai: .projectArchitecture
            case .atomicPlan: .atomicTaskPlanning
            }
        }
    }

    @Test("Mounted initial engineering profile binds actual Ordinary, Point and Orchestrator requests without dropping legacy project policy",
          arguments: [ContextMode.normal, .pointContext, .orchestrator])
    func actualEngineeringGuidance(mode: ContextMode) async throws {
        for scenario in GuidedEngineering.allCases {
            try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                               contextMode: mode, guidedEngineering: scenario)
        }
    }

    @Test("Captured Orchestrator keeps original human and owner; newer user or Stop revokes approval",
          arguments: [false, true])
    func actualOwnedOrchestratorToolAuthority(stopDuringAssessment: Bool) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
            contextMode: .orchestrator, guidedEngineering: .implementation,
            approvalAuthorityStopDuring: stopDuringAssessment)
    }

    @Test("Mounted editorial sends the exact reviewed user appendix or denies the stale first physical POST",
          arguments: [ContextMode.pointContext, .orchestrator], [false, true])
    func actualEditorialDispatch(mode: ContextMode, accepted: Bool) async throws {
        try await exercise(standalone: false, mutation: .none, contextMode: mode, editorialAccepted: accepted)
    }

    @Test("Actual ordinary completed H05 lineage then a genuine new human retains the task and refuses stale/foreign sources")
    func actualOrdinaryContinuationLineage() async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                           guidedEngineering: .implementation, lineageExercise: true)
    }

    @Test("Actual ordinary next genuine human retains the same verified stack or falls back to full H05 when its manifest changed",
          arguments: [false, true])
    func actualOwnedStackContinuationLineage(stale: Bool) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                           guidedEngineering: .implementation, lineageExercise: true, ownedStackExercise: true,
                           ordinaryStackStale: stale)
    }

    @Test("Fresh Point and Orchestrator Swift stack reaches physical POST or changed manifest denies its very first POST",
          arguments: [ContextMode.pointContext, .orchestrator], [false, true])
    func actualPointOwnedStack(mode: ContextMode, stale: Bool) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                           contextMode: mode, guidedEngineering: .implementation, ownedStackExercise: true,
                           pointStackStale: stale)
    }

    @Test("Actual mounted ordinary metadata is local-only after the physical request starts")
    func actualOrdinaryOwnedMetadata() async throws {
        try await exercise(standalone: false, mutation: .none, ordinaryMetadataReview: true)
    }

    @Test("Actual ordinary requirements completion and a localized explicit human technical specification request select only the next read-only stage",
          arguments: [GuidedEngineering.architecture, .architectureRussian, .architectureThai])
    private func actualOrdinaryExplicitSpecificationStage(scenario: GuidedEngineering) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                           guidedEngineering: scenario, lineageExercise: true)
    }

    @Test("General build-mode tool capability alone does not suppress genuine discussion")
    func projectDiscussionNotSuppressedByTools() {
        let text = "Brainstorm possibilities"
        let recommendation = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: text, mode: .build)
        let legacy = TaskInstructionCatalog.harness(message: text)
        #expect(recommendation.recommendedProfile == .brainstorm && legacy.isGeneral)
        #expect(legacy.tools.contains(.writeFile))
        #expect(ProjectTaskGuidanceAdmission.permits(recommendation, legacyDecision: legacy, originalPrompt: text))
        let neutral = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Hello", mode: .build)
        #expect(neutral.source == .neutralFallback)
        #expect(ProjectTaskGuidanceAdmission.permits(neutral, legacyDecision: TaskInstructionCatalog.harness(message: "Hello"),
                                                     originalPrompt: "Hello"))
    }

    @Test("Mixed affirmative project execution is distinct from read-only discussion or a quoted action",
          arguments: [("Investigate the Swift parser and fix the bug", false),
                      ("Research the Swift API, then implement the missing code", false),
                      ("Исследуй баг Swift и исправь код", false),
                      ("Research how to fix the Swift parser without editing", true),
                      ("Brainstorm ways to fix the Swift bug", true),
                      ("Research the quoted phrase “and fix the Swift parser”", true),
                      ("Research the Swift bug and fix the parser “", false),
                      ("Исследуй баг Swift, но не меняй код", true)])
    func mixedIntentIsNotDiscussion(prompt: String, expected: Bool) {
        let recommendation = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build, isSoftwareProject: true)
        let legacy = TaskInstructionCatalog.harness(message: prompt)
        #expect(!legacy.isGeneral && legacy.changesCode)
        #expect(ProjectTaskGuidanceAdmission.permits(recommendation, legacyDecision: legacy, originalPrompt: prompt) == expected)
    }

    /// - Input: actual mounted selected scope, fixed synthetic request and optional changed owner.
    /// - Output: exact saved capture and one real human row, or no stale advisory receipt.
    /// - What: use production capture, handoff and direct preparation, never performDirectSend.
    /// - Dependencies: existing mounted probe, ComposerTurnHandoff, bounded human SQL.
    func exerciseBrowserApproval(mode: ContextMode, fixture: BrowserApprovalFixture) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true, contextMode: mode, browserWire: fixture)
    }

    private func exercise(standalone: Bool, mutation: Mutation, verifyFinalHost: Bool = false,
                          contextMode: ContextMode = .normal, legacyEngineering: LegacyEngineering? = nil,
                          guidedEngineering: GuidedEngineering? = nil,
                          languageScenario: CanonicalGuidanceLanguageScenario? = nil,
                          editorialAccepted: Bool? = nil, lineageExercise: Bool = false,
                          ordinaryMetadataReview: Bool = false, ownedStackExercise: Bool = false,
                          pointStackStale: Bool = false, ordinaryStackStale: Bool = false,
                          hostAutomaticOrigin: Bool = false,
                          approvalAuthorityStopDuring: Bool? = nil, browserWire: BrowserApprovalFixture? = nil) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let oldLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = oldLanguage }
        let defaults = TestDefaults("mounted-guidance-composer")
        defer { defaults.removeDomain() }
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = root.appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString,
                                               isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent().standardizedFileURL == root)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(standalone: standalone, home: home, defaults: defaults, contextMode: contextMode, browserWire: browserWire)
        if let browserWire { try browserWire.install(state: state, home: home) }
        if let languageScenario {
            // Only this mounted synthetic AppState uses the chosen UI locale.
            state.updateSettings { $0.language = languageScenario.uiLanguage.rawValue }
            #expect(state.appLanguage == languageScenario.uiLanguage)
            let model = state.effectiveSelectedModel()
            ModelCallParametersStore.set(.init(systemPrompt: languageScenario.ownerRules),
                                         for: model, defaults: defaults)
            let captured = ModelParameterResolver.parameters(for: model, defaults: defaults).systemPrompt
            #expect(captured?.utf8.elementsEqual(languageScenario.ownerRules.utf8) == true)
        }
        if editorialAccepted != nil { try seedEditorialFixture(database: state.databaseBridge.db) }
        if ownedStackExercise { try seedOrdinaryMetadataFixture(state: state) }
        if ordinaryMetadataReview {
            state.agentMode = .build
            state.updateSettings { $0.language = AppLanguage.english.rawValue }
            try seedOrdinaryMetadataFixture(state: state)
        }
        if let guidedEngineering { state.agentMode = guidedEngineering.mode }
        else if legacyEngineering != nil { state.agentMode = .build }
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == root)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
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
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
            y: (screens.map(\.minY).min() ?? 0) - 1200, width: 800, height: 540)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = TaskGuidanceComposerOffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            probe.clear()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        for _ in 0..<120 {
            if probe.isReady, visibility.livePresentationID != nil { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(visibility.isPrimaryBacked && visibility.livePresentationID != nil)
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0
            && NSApp.keyWindow === previousKey && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        let panel = try #require(probe.takeOnce(), "The installed primary composer must be mounted")
        try #require(panel.commandPresentationOwner() != nil)
        if let editorialAccepted {
            try await verifyEditorialDispatch(panel: panel, state: state, store: store, chat: chat,
                accepted: editorialAccepted)
        } else if ordinaryMetadataReview {
            try await verifyOrdinaryMetadataDispatch(panel: panel, state: state, store: store, chat: chat)
        } else {
            try await verifyPreparer(panel: panel, state: state, store: store, chat: chat, foreign: foreign,
                                     sessionVisit: visibility.livePresentationID, mutation: mutation,
                                     verifyFinalHost: verifyFinalHost, legacyEngineering: legacyEngineering,
                                     guidedEngineering: guidedEngineering, languageScenario: languageScenario,
                                     lineageExercise: lineageExercise, ownedStackExercise: ownedStackExercise, pointStackStale: pointStackStale,
                                     ordinaryStackStale: ordinaryStackStale, hostAutomaticOrigin: hostAutomaticOrigin,
                                     approvalAuthorityStopDuring: approvalAuthorityStopDuring, browserWire: browserWire)
        }
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow && !state.serverConnected)
    }

    /// - Input: fixed private namespace and isolated defaults.
    /// - Output: actual saved project or actual reserved standalone selection and empty synthetic foreign chat.
    /// - What: use only local synthetic provider metadata and deny all network from the fixture's MiMo client.
    /// - Dependencies: AppState, local provider defaults, in-memory SQLite, actual project registry.
    private func makeState(standalone: Bool, home: URL, defaults: TestDefaults, contextMode: ContextMode,
                           browserWire: BrowserApprovalFixture? = nil) async throws -> AppState {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db), requestDiagnostics: .disabled)
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment, uiServices: uiServices)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let directory: String
        if standalone {
            let workspace = state.standaloneWorkspace
            try #require(workspace.id == ChatSession.standaloneProjectKey && workspace.path == workspace.id)
            state.selectedWorkspace = workspace
            directory = workspace.path
        } else {
            let project = home.appendingPathComponent("project", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let path = ChatSession.normalizedPath(project.path)
            let registered = ProjectRegistryEntry(path: path)
            try #require(registered.id.utf8.elementsEqual(path.utf8) && registered.path.utf8.elementsEqual(path.utf8))
            let workspace = Workspace(id: path, name: "Synthetic registered project", path: path)
            try db.insertProject(id: workspace.id, name: workspace.name, path: workspace.path)
            state.projectRegistryEntries = [registered]
            state.workspaces = [workspace]
            state.selectedWorkspace = workspace
            directory = path
        }
        let foreignDirectory = try browserWire?.makeForeignWorkspace(state: state, home: home) ?? directory
        let sessions = ["A", "B"].map { label in
            ChatSession(id: "guidance-" + label + "-" + UUID().uuidString, title: "Synthetic " + label,
                        directory: label == "A" ? directory : foreignDirectory, contextModeRaw: contextMode.rawValue)
        }
        for session in sessions {
            try db.insertSession(id: session.id, projectId: session.directory, title: session.title, directory: session.directory)
        }
        state.sessions = sessions
        state.selectedSession = sessions[0]
        let provider = LocalProviderConfig(id: "guidance-synthetic-local-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: browserWire?.modelPort ?? 1, models: ["guidance-synthetic-first", "guidance-synthetic-second"])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = provider.id
        state.selectedModel = provider.models[0]
        state.agentMode = .plan
        if contextMode != .normal {
            // Effective point/orchestrator mode requires an assigned internal model.
            // This is the same isolated synthetic local model, never a live provider.
            let internalModel = InternalModelRef(providerID: provider.id, modelID: provider.models[0])
            environment.internalModels.replaceAll([internalModel])
            try #require(environment.internalModels.models == [internalModel])
        }
        state.contextMode = contextMode
        try #require(state.modelRoutingConfiguration.mode == .single)
        try #require(state.effectiveContextMode == contextMode)
        try #require(state.projectFileIndexWatcher == nil && state.localProviderIDs.contains(provider.id))
        return state
    }

    /// - Input: installed native view, exact saved chat A, empty B and optional mutation after capture.
    /// - Output: one actual persisted human, no assistant attempt and exact provisional receipt only if live.
    /// - What: execute the production capture, handoff and prepareDirectSendTurn but stop before real provider path.
    /// - Dependencies: current native ownership/read scope and actual serializer, no synthetic result injection.
    private func verifyPreparer(panel: ChatPanelView, state: AppState, store: MessageStore, chat: ChatSession,
                                foreign: ChatSession, sessionVisit: UUID?, mutation: Mutation,
                                verifyFinalHost: Bool, legacyEngineering: LegacyEngineering?,
                                guidedEngineering: GuidedEngineering?,
                                languageScenario: CanonicalGuidanceLanguageScenario?, lineageExercise: Bool,
                                ownedStackExercise: Bool, pointStackStale: Bool, ordinaryStackStale: Bool,
                                hostAutomaticOrigin: Bool,
                                approvalAuthorityStopDuring: Bool?, browserWire: BrowserApprovalFixture?) async throws {
        let prompt = browserWire?.prompt ?? languageScenario?.prompt ?? guidedEngineering?.prompt ?? legacyEngineering?.prompt ?? "Brainstorm possibilities e\u{0301}"
        let predecessorCandidate = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(predecessorCandidate)
        let origin: ComposerSendProvenance = hostAutomaticOrigin ? .hostAutomatic : .composerHuman
        let guidance = panel.captureGuidanceForSend(origin: origin, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        if hostAutomaticOrigin {
            #expect(guidance.ordinary == nil && guidance.routed == nil)
            let actual = await panel.prepareDirectSendTurn(text: prompt, files: [], images: [], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id,
                capturedPredecessor: predecessor, composerGuidance: guidance.ordinary)
            let prepared = try #require(actual)
            #expect(prepared.composerGuidance == nil)
            let saved = try #require(prepared.appendedUserMessageID)
            let rows = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
            #expect(rows.count == 1 && rows.first?.id == saved && rows.first?.content == prompt)
            return
        }
        let capture = try #require(guidance.ordinary)
        let apiGuidance = panel.captureGuidanceForSend(origin: .apiHuman, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        #expect(apiGuidance.ordinary?.pending.scope.owner.sessionID == capture.pending.scope.owner.sessionID)
        #expect(capture.pending.scope.owner.sceneVisit == sessionVisit)
        #expect(capture.pending.scope.owner.sessionID == Data(chat.id.utf8))
        #expect(capture.pending.scope.owner.projectRoot == (chat.directory == ChatSession.standaloneProjectKey
            ? nil : Data(chat.directory.utf8)))
        #expect(capture.pending.scope.bridge == ObjectIdentifier(state.databaseBridge))
        if ownedStackExercise {
            let stack = try #require(capture.pending.scope.stackEvidence)
            #expect(stack.verifiedStack == "Swift" && capture.pending.scope.verifiedStackLabel == "Swift")
            #expect(stack.manifestIdentitySHA256.count == 64)
        }
        #expect(panel.captureComposerTaskGuidance(predecessor: nil, prompt: prompt, files: [], images: []) == nil)
        #expect(panel.captureComposerTaskGuidance(predecessor: predecessor, prompt: "/fixture", files: [], images: []) == nil)
        #expect(panel.captureComposerTaskGuidance(predecessor: predecessor, prompt: prompt,
            files: [FileInfo(name: "fixture.txt", type: .unknown)], images: []) == nil)
        let originalVisit = capture.pending.scope.backendChatEpoch
        let handoff = ComposerTurnHandoff(text: prompt, files: [], images: [], sessionID: chat.id,
                                        includeGuide: nil, taskGuidance: capture)
        switch mutation {
        case .none: break
        case .returnedChat:
            state.selectedSession = foreign
            store.currentSessionID = foreign.id
            state.selectedSession = chat
            store.currentSessionID = chat.id
            #expect(state.workspaceSceneBackendVisit.chatOwnershipEpoch != originalVisit)
        case .model: state.selectedModel = "guidance-synthetic-second"
        case .agentMode: state.agentMode = .build
        }
        var actual: DirectSendPreparationResult?
        let delivered = await handoff.deliver { payload in
            actual = await panel.prepareDirectSendTurn(text: payload.text, files: payload.files, images: payload.images,
                agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil,
                explicitSessionID: payload.sessionID, capturedPredecessor: predecessor,
                composerGuidance: payload.taskGuidance)
        }
        #expect(delivered)
        let prepared = try #require(actual)
        let savedID = try #require(prepared.appendedUserMessageID)
        if let languageScenario {
            #expect(state.appLanguage == languageScenario.uiLanguage)
            #expect(prepared.capturedParameters.systemPrompt?.utf8.elementsEqual(languageScenario.ownerRules.utf8) == true)
        }
        let bridge = state.databaseBridge
        let rows = try bridge.db.getMessagesBySession(sessionId: chat.id)
        try #require(rows.count == 1)
        #expect(rows[0].id == savedID && rows[0].role == "user" && !rows[0].isFinished)
        #expect(rows[0].content.utf8.elementsEqual(prompt.utf8))
        #expect(store.messages(in: chat.id).map(\.id) == [savedID])
        #expect((try bridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        #expect(!store.hasUnsavedHistoryChanges && state.environment.turnPhases.turn(for: chat.id) == nil)
        #expect(prepared.capturedRoute.primary?.baseURL == "http://127.0.0.1:\(browserWire?.modelPort ?? 1)/v1")
        #expect(prepared.capturedMCPBindingsForDirectTurn([]) == [])
        var perRole = prepared
        perRole.capturedRoutingMode = .perRole
        // A manually changed mode cannot invent the originally captured writer authorization.
        #expect(perRole.capturedMCPBindingsForDirectTurn([]) == nil)
        if !prepared.capturedProjectRoot.isEmpty && prepared.agentMode != .plan {
            let witness = try #require(try bridge.db.captureRoutedProjectRegistry(predecessor))
            #expect(try bridge.db.isRoutedProjectRegistryCurrent(witness))
            let routes = CapturedRoutedWriterRoutes(configuration: .init(mode: .perRole),
                primary: state.primaryModelAssignment(), context: state.roleTransportContext(agentMode: prepared.agentMode))
            try #require(routes.hasExecutionWriter)
            perRole.capturedRoutedWriterAuthorization = .init(registry: witness, routes: routes)
            #expect(perRole.capturedMCPBindingsForDirectTurn([]) == [])
            var foreignRoot = perRole
            foreignRoot.capturedToolRoot += "/foreign"
            #expect(foreignRoot.capturedMCPBindingsForDirectTurn([]) == nil)
            var noScope = perRole
            noScope.ordinaryPredecessorScope = nil
            #expect(noScope.capturedMCPBindingsForDirectTurn([]) == nil)
        }
        if mutation == .none {
            let receipt = try #require(prepared.composerGuidance)
            #expect(savedID == capture.userID && receipt.authored.pending == capture.pending)
            #expect(receipt.plan.receipt.taskOwner == capture.pending.scope.owner)
            if ownedStackExercise {
                #expect(receipt.authored.pending.scope.stackEvidence == capture.pending.scope.stackEvidence)
                #expect(receipt.plan.receipt.recommendation.catalogHint?.verifiedStack == "Swift")
            }
            let expectedProfile: TaskGuidanceProfile = browserWire != nil ? .research
                : languageScenario?.expectedProfile ?? guidedEngineering?.profile ?? legacyEngineering?.profile ?? .brainstorm
            #expect(receipt.plan.receipt.recommendation.recommendedProfile == expectedProfile)
            if let guidedEngineering, [.architecture, .architectureRussian, .architectureThai].contains(guidedEngineering) {
                #expect(receipt.plan.receipt.stageContext.scope == .newProduct)
                #expect(receipt.plan.receipt.stageContext.stage == .requirements)
                #expect(receipt.plan.receipt.selectedCards == [.requirements])
            }
            if legacyEngineering == .neutral { #expect(receipt.plan.receipt.recommendation.source == .neutralFallback) }
            if browserWire != nil {
                #expect(prepared.capturedBrowserTab?.tabID == browserWire?.originalTab)
            } else if let languageScenario {
                #expect(receipt.plan.receipt.selectedCards == languageScenario.expectedCards)
            } else if guidedEngineering == nil || guidedEngineering == .implementation || guidedEngineering == .repair {
                #expect(receipt.plan.receipt.selectedCards.isEmpty)
            } else {
                #expect(!receipt.plan.receipt.selectedCards.isEmpty)
            }
            let observed = try bridge.db.readTaskGuidanceLatestHuman(owner: predecessor.owner,
                expectedStorage: predecessor.storage, userID: savedID, rawAuthoredText: prompt)
            #expect(observed.record.metadata != nil && observed.parts.count == 1)
            #expect(TaskGuidanceOwnerReceipt.observePersistedHuman(capture.pending,
                scope: capture.pending.scope, observation: observed) == receipt.authored)
            if verifyFinalHost {
                if legacyEngineering != nil {
                    try verifyLegacyProjectEngineering(panel: panel, state: state, prepared: prepared, prompt: prompt)
                } else if prepared.collectionMode == .normal {
                    try await verifyBoundHost(panel: panel, state: state, store: store, prepared: prepared,
                                              prompt: prompt, expectedProfile: expectedProfile, languageScenario: languageScenario,
                                              lineageExercise: lineageExercise, ordinaryStackStale: ordinaryStackStale)
                } else {
                    try await verifyPointBoundHost(panel: panel, state: state, store: store, prepared: prepared,
                                                   prompt: prompt, expectedProfile: expectedProfile, languageScenario: languageScenario,
                                                   pointStackStale: pointStackStale,
                                                   approvalAuthorityStopDuring: approvalAuthorityStopDuring, browserWire: browserWire)
                }
            }
        } else {
            #expect(savedID != capture.userID && prepared.composerGuidance == nil)
        }
    }

    /// Confirm both actual mounted preflight paths leave a legacy engineering
    /// request and its existing project workflow alone, with no provider operation.
    private func verifyLegacyProjectEngineering(panel: ChatPanelView, state: AppState,
                                                prepared: DirectSendPreparationResult, prompt: String) throws {
        #expect(prepared.agentMode == .build && !prepared.capturedProjectRoot.isEmpty)
        let legacy = TurnDelivery.build(route: prepared.capturedRoute.route, userRules: "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode,
            homeDirectory: state.registryHomeDirectory, message: prompt, archive: .disabled,
            contextMode: prepared.collectionMode, capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        #expect(!legacy.decision.isGeneral && legacy.decision.changesCode)
        #expect(legacy.text.contains(TurnDelivery.projectWorkflow))
        let timeZone = try #require(TimeZone(secondsFromGMT: 0))
        if prepared.collectionMode == .normal {
            let context = SendContextPreparationLogic.prepare(message: prompt, records: [],
                projectPath: prepared.capturedProjectRoot, isEnabled: false)
            #expect(panel.makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: prompt,
                preparation: context, instruction: legacy, initialPlainComposer: true,
                capturedDate: Date(timeIntervalSince1970: 0), timeZone: timeZone, finishReport: { _, _ in nil }) == nil)
        } else {
            #expect(panel.makePointTaskGuidancePreflight(prepared: prepared, prompt: prompt,
                instruction: legacy, initialPlainComposer: true,
                capturedDate: Date(timeIntervalSince1970: 0), timeZone: timeZone) == nil)
        }
    }

}
#endif
