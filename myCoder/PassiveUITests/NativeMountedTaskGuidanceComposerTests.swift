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
/// production hook. The final-host test binds an in-memory assistant shell
/// and encodes the real projected body without a provider or tool dispatch.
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

    @Test("Project guidance never replaces a specifically classified code change with a neutral fallback",
          arguments: [ContextMode.normal, .pointContext, .orchestrator])
    func projectEngineeringPreservesLegacy(mode: ContextMode) async throws {
        try await exercise(standalone: false, mutation: .none, verifyFinalHost: true,
                           contextMode: mode, legacyEngineering: true)
    }

    @Test("General build-mode tool capability alone does not suppress genuine discussion")
    func projectDiscussionNotSuppressedByTools() {
        let text = "Brainstorm possibilities"
        let recommendation = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: text, mode: .build)
        let legacy = TaskInstructionCatalog.harness(message: text)
        #expect(recommendation.recommendedProfile == .brainstorm && legacy.isGeneral)
        #expect(legacy.tools.contains(.writeFile))
        #expect(ProjectTaskGuidanceAdmission.permits(recommendation, legacyDecision: legacy))
        let neutral = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Hello", mode: .build)
        #expect(neutral.source == .neutralFallback)
        #expect(ProjectTaskGuidanceAdmission.permits(neutral, legacyDecision: TaskInstructionCatalog.harness(message: "Hello")))
    }

    /// - Input: actual mounted selected scope, fixed synthetic request and optional changed owner.
    /// - Output: exact saved capture and one real human row, or no stale advisory receipt.
    /// - What: use production capture, handoff and direct preparation, never performDirectSend.
    /// - Dependencies: existing mounted probe, ComposerTurnHandoff, bounded human SQL.
    private func exercise(standalone: Bool, mutation: Mutation, verifyFinalHost: Bool = false,
                          contextMode: ContextMode = .normal, legacyEngineering: Bool = false) async throws {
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
        let state = try await makeState(standalone: standalone, home: home, defaults: defaults, contextMode: contextMode)
        if legacyEngineering { state.agentMode = .build }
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
        try await verifyPreparer(panel: panel, state: state, store: store, chat: chat, foreign: foreign,
                                 sessionVisit: visibility.livePresentationID, mutation: mutation,
                                 verifyFinalHost: verifyFinalHost, legacyEngineering: legacyEngineering)
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow && !state.serverConnected)
    }

    /// - Input: fixed private namespace and isolated defaults.
    /// - Output: actual saved project or actual reserved standalone selection and empty synthetic foreign chat.
    /// - What: use only local synthetic provider metadata and deny all network from the fixture's MiMo client.
    /// - Dependencies: AppState, local provider defaults, in-memory SQLite, actual project registry.
    private func makeState(standalone: Bool, home: URL, defaults: TestDefaults, contextMode: ContextMode) async throws -> AppState {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db))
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
        let sessions = ["A", "B"].map { label in
            ChatSession(id: "guidance-" + label + "-" + UUID().uuidString, title: "Synthetic " + label,
                        directory: directory, contextModeRaw: contextMode.rawValue)
        }
        for session in sessions {
            try db.insertSession(id: session.id, projectId: directory, title: session.title, directory: directory)
        }
        state.sessions = sessions
        state.selectedSession = sessions[0]
        let provider = LocalProviderConfig(id: "guidance-synthetic-local-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: 1, models: ["guidance-synthetic-first", "guidance-synthetic-second"])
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
                                verifyFinalHost: Bool, legacyEngineering: Bool) async throws {
        let prompt = legacyEngineering ? "Could you change the Swift code to expose this profile?"
            : "Brainstorm possibilities e\u{0301}"
        let predecessorCandidate = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(predecessorCandidate)
        let capture = try #require(panel.captureComposerTaskGuidance(predecessor: predecessor,
            prompt: prompt, files: [], images: []))
        #expect(capture.pending.scope.owner.sceneVisit == sessionVisit)
        #expect(capture.pending.scope.owner.sessionID == Data(chat.id.utf8))
        #expect(capture.pending.scope.owner.projectRoot == (chat.directory == ChatSession.standaloneProjectKey
            ? nil : Data(chat.directory.utf8)))
        #expect(capture.pending.scope.bridge == ObjectIdentifier(state.databaseBridge))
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
        let bridge = state.databaseBridge
        let rows = try bridge.db.getMessagesBySession(sessionId: chat.id)
        try #require(rows.count == 1)
        #expect(rows[0].id == savedID && rows[0].role == "user" && !rows[0].isFinished)
        #expect(rows[0].content.utf8.elementsEqual(prompt.utf8))
        #expect(store.messages(in: chat.id).map(\.id) == [savedID])
        #expect((try bridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        #expect(!store.hasUnsavedHistoryChanges && state.environment.turnPhases.turn(for: chat.id) == nil)
        #expect(prepared.capturedRoute.primary?.baseURL == "http://127.0.0.1:1/v1")
        #expect(prepared.capturedMCPBindingsForDirectTurn([]) == [])
        var perRole = prepared
        perRole.capturedRoutingMode = .perRole
        #expect(perRole.capturedMCPBindingsForDirectTurn([]) == nil)
        if mutation == .none {
            let receipt = try #require(prepared.composerGuidance)
            #expect(savedID == capture.userID && receipt.authored.pending == capture.pending)
            #expect(receipt.plan.receipt.taskOwner == capture.pending.scope.owner)
            #expect(receipt.plan.receipt.recommendation.recommendedProfile == (legacyEngineering ? .conversation : .brainstorm))
            if legacyEngineering { #expect(receipt.plan.receipt.recommendation.source == .neutralFallback) }
            #expect(receipt.plan.receipt.selectedCards.isEmpty)
            let observed = try bridge.db.readTaskGuidanceLatestHuman(owner: predecessor.owner,
                expectedStorage: predecessor.storage, userID: savedID, rawAuthoredText: prompt)
            #expect(observed.record.metadata != nil && observed.parts.count == 1)
            #expect(TaskGuidanceOwnerReceipt.observePersistedHuman(capture.pending,
                scope: capture.pending.scope, observation: observed) == receipt.authored)
            if verifyFinalHost {
                if legacyEngineering {
                    try verifyLegacyProjectEngineering(panel: panel, state: state, prepared: prepared, prompt: prompt)
                } else if prepared.collectionMode == .normal {
                    try await verifyBoundHost(panel: panel, state: state, store: store, prepared: prepared, prompt: prompt)
                } else {
                    try await verifyPointBoundHost(panel: panel, state: state, store: store, prepared: prepared, prompt: prompt)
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

    /// - Input: actual mounted composer after the real persisted human append.
    /// - Output: exact final profile on the generated JSON body, but no POST.
    /// - What: exercise the mounted host, real shell, H05 read and dispatch-owner rejection.
    /// - Dependencies: ordinary guidance host, DirectChatClient serializer and H05 binding.
    private func verifyBoundHost(panel: ChatPanelView, state: AppState, store: MessageStore,
                                 prepared: DirectSendPreparationResult, prompt: String) async throws {
        let primary = try #require(prepared.capturedRoute.primary)
        let predecessor = try #require(prepared.ordinaryPredecessorScope)
        let session = try #require(prepared.sendSessionID)
        // The production contract builder, excluding the legacy global prompt
        // archive so the fixture never initializes or reads the real profile.
        let projectless = prepared.capturedProjectRoot.isEmpty
        let instruction = TurnDelivery.build(route: prepared.capturedRoute.route, userRules: "",
            projectRoot: projectless ? "" : prepared.capturedToolRoot, isProject: !projectless, agentMode: prepared.agentMode,
            homeDirectory: state.registryHomeDirectory, message: prompt,
            archive: .disabled, contextMode: .normal,
            capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        let context = SendContextPreparationLogic.prepare(message: prompt, records: [],
            projectPath: prepared.capturedProjectRoot, isEnabled: false)
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let host = try #require(panel.makeOrdinaryTaskGuidanceHost(prepared: prepared, prompt: prompt,
            preparation: context, instruction: instruction, initialPlainComposer: true,
            capturedDate: Date(timeIntervalSince1970: 0), timeZone: utc, finishReport: { _, _ in nil }))
        #expect(host.currentScope(panel: panel, primary: primary) == host.provisional.authored.pending.scope)
        #expect(host.environment.workingDirectory == (projectless ? nil : prepared.capturedProjectRoot))
        #expect(!host.environment.isGitRepository)
        if !projectless {
            #expect(instruction.directProjectEnvironment?.workingDirectory == prepared.capturedProjectRoot)
        }
        // The actual composer updates its persisted human metadata before the assistant shell.
        let humanID = try #require(prepared.appendedUserMessageID)
        store.update(id: humanID, in: session) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: [])
                + SendContextPreparationLogic.contextParts(context)
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
        }
        // Final H05 binding below checks the original authored row and exact text-part identity.
        let phase = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: session, assistantID: prepared.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        guard case .ordinary(let admission) = prepared.directHistoryAdmission(rawText: prompt, warning: nil) else {
            Issue.record("Actual composer should keep ordinary history admission")
            return
        }
        let schemas = instruction.contract.nativeTools(supported: ProviderCapabilityGates.canUseTools(
            modelID: primary.model, providerID: primary.providerID,
            providers: state.serverProviders, customProviders: state.customProviders))
        let directParts = MessagePartsBuilder.build(text: context.modelText, files: [], images: [])
            .compactMap(\.openAICompatible)
        let bound = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn,
            modelText: context.modelText, directParts: directParts, system: instruction.text,
            dialect: schemas == nil ? .text : .native, bridge: state.databaseBridge, store: store, phases: phase,
            expectedScope: predecessor, resolveGuidance: { snapshot in
                try host.resolve(panel: panel, primary: primary, snapshot: snapshot, turn: turn, phases: phase,
                                 instruction: instruction, nativeTools: schemas)
            })
        defer { store.unbindOrdinaryWirePresentation(bound.binding) }
        let final = try #require(bound.taskGuidance)
        let body = DirectChatClient.requestBody(model: primary.model, messages: bound.messages,
                                                stream: true, tools: schemas)
        let json = try #require(body.objectValue)
        #expect(final.guidance.recommendation.recommendedProfile == .brainstorm)
        #expect(final.instruction.contract.names == instruction.contract.names && final.advertisedNativeTools == schemas)
        #expect(instruction.contract.capturedAdmission != nil && final.instruction.contract.capturedAdmission != nil)
        let unknown = WebToolCall(name: "ga3_unadvertised_fixture", arguments: [:])
        #expect(final.instruction.contract.capturedAdmission?.decision(for: unknown, liveMCP: .absent)
                == .refused(.unknownName))
        #expect(bound.systemPrompt == final.instruction.text && bound.systemPrompt != instruction.text)
        #expect(final.instruction.directProjectEnvironment == instruction.directProjectEnvironment)
        #expect(bound.systemPrompt.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(bound.systemPrompt.contains(projectless ? "No project selected." : "Working directory (JSON string):"))
        if !projectless { #expect(bound.systemPrompt.contains("Git repository: no")) }
        #expect(!bound.systemPrompt.contains("TDD"))
        #expect(bound.messages.map(\.role) == ["system", "user"])
        #expect(bound.messages.map(\.content) == [bound.systemPrompt, prompt])
        #expect(bound.messages.last?.content.utf8.elementsEqual(prompt.utf8) == true)
        #expect(json["messages"] == .array(bound.messages.map { $0.openAIWireJSON() }))
        let journal = panel.finalTaskGuidanceJournalSummary(final.instruction, receipt: final.guidance)
        #expect(journal.contains("Task guidance profile: brainstorm"))
        #expect(panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: prepared.capturedToolRoot,
            isProjectless: projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        #expect(!panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: nil,
            isProjectless: projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        #expect(!panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: prepared.capturedToolRoot,
            isProjectless: !projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        try verifyPendingHostFence(host, primary: primary, panel: panel, state: state, store: store, bound: bound)
        // A changed visible model refuses the pending first POST, not the stored tool owner of
        // a legitimately admitted background attempt. This predicate alone authorizes no tool.
        #expect(panel.capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: prepared.capturedToolRoot,
            isProjectless: projectless, predecessor: predecessor, preparedOrdinary: bound, handoff: nil, knownNotice: nil))
        let rows = try state.databaseBridge.db.readOrdinaryStoredHistory(owner: predecessor.owner,
            expectedStorage: predecessor.storage, includeOrdinaryWireLedger: true)
        #expect(rows.entries.map(\.record.content) == [prompt, ""])
        #expect(rows.recordedTurns.isEmpty)
    }

    /// Actual point compiler, ordered material receipt and real stored assistant shell.
    /// No provider transport or post-start event is fabricated.
    private func verifyPointBoundHost(panel: ChatPanelView, state: AppState, store: MessageStore,
                                      prepared: DirectSendPreparationResult, prompt: String) async throws {
        let primary = try #require(prepared.capturedRoute.primary)
        let predecessor = try #require(prepared.ordinaryPredecessorScope)
        let session = try #require(prepared.sendSessionID)
        let human = try #require(prepared.appendedUserMessageID)
        let legacy = TurnDelivery.build(route: prepared.capturedRoute.route, userRules: "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: prepared.agentMode,
            homeDirectory: state.registryHomeDirectory, message: prompt, archive: .disabled,
            contextMode: prepared.collectionMode, capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        #expect(PointTaskGuidancePreflight.supportsStoredOwner(predecessor.owner))
        let timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let preflight = try #require(panel.makePointTaskGuidancePreflight(prepared: prepared, prompt: prompt,
            instruction: legacy, initialPlainComposer: true, capturedDate: Date(timeIntervalSince1970: 0),
            timeZone: timeZone))
        let actual = preflight.instruction
        #expect(actual.text.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(!actual.text.contains("TDD"))
        let compiled = SendContextPreparationLogic.prepare(message: prompt, records: [],
            projectPath: prepared.capturedProjectRoot, isEnabled: true, systemPrompt: actual.text, language: .english)
        let ordered = await PointMaterialPreparation.prepare(compiled, previous: [])
        let context = ordered.preparation
        let pack = try #require(context.pack)
        #expect(pack.systemPrompt == actual.text && context.onlyCurrentRequest)
        #expect(pack.sections.filter { $0.title == "Запрос" }.first?.body.utf8.elementsEqual(prompt.utf8) == true)
        let parts = SendContextPreparationLogic.contextParts(context)
        try #require(parts.count == 1)
        let now = Date()
        let snapshot = PointRequestSnapshot(requestID: prepared.messageID, userID: human,
            assistantID: prepared.assistantID, mode: prepared.collectionMode, recordedAt: now,
            sessionID: session, projectRoot: prepared.capturedProjectRoot, prompt: prompt,
            materials: ordered.materials, sources: [], omitted: pack.manifest.dropped.count)
        store.update(id: human, in: session) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: []) + parts
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
            row.sendInfo?.recordedContextCollection = .init(mode: prepared.collectionMode,
                enteredPointCollection: true, observedAt: now)
            row.sendInfo?.pointRequest = snapshot
        }
        let notice = context.warning.map(TurnNoticeBuilder.warningNotice)
        if let notice { store.append(notice, to: session) }
        let turn = state.beginGeneration(sessionID: session, assistantID: prepared.assistantID, awaitingDispatch: true)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        let input = try #require(preflight.bindCompilation(preparation: context, snapshot: snapshot,
            rawPrompt: prompt, modelText: context.modelText, parts: parts, knownNotice: notice, report: nil,
            panel: panel, turn: turn))
        let stored = try state.databaseBridge.db.readTaskGuidancePointStored(owner: predecessor.owner,
            expectedStorage: predecessor.storage, expected: input.expected)
        #expect(preflight.provisional.authored.matchesPointStored(stored))
        #expect(input.assistantRowID == stored.assistantRowID && input.attemptID == turn.ordinaryWireAttemptID)
        let wire = ChatHistoryBuilder.messages(systemPrompt: actual.text, priorTurns: [],
            userText: context.modelText, parts: MessagePartsBuilder.build(text: context.modelText, files: [], images: []))
        #expect(wire.map(\.role) == ["system", "user"])
        #expect(wire.last?.content.utf8.elementsEqual(context.modelText.utf8) == true)
        let fence = PointTaskGuidanceDispatchFence()
        try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
            instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        #expect(store.streamingSessionIDs.contains(session))
        store.update(id: human, in: session) { $0.parts.append(.text("foreign compiled part")) }
        #expect(throws: DirectRouteInvalidated.self) {
            try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
                instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        }
        if prepared.collectionMode == .pointContext {
            // Altered persisted human proof: only exact local shell may be retired.
            panel.retireUnsentPointGuidance(turn, input: input)
            try verifyRetiredPointShell(state: state, store: store, turn: turn, persisted: false)
            return
        }
        store.update(id: human, in: session) { $0.parts = MessagePartsBuilder.displayParts(text: prompt, images: []) + parts }
        try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
            instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        state.selectedModel = "guidance-synthetic-second"
        #expect(throws: DirectRouteInvalidated.self) {
            try fence.authorize(input, panel: panel, turn: turn, primary: primary, target: primary,
                instruction: actual, nativeTools: preflight.nativeTools, modelText: context.modelText)
        }
        // Changed picker, unchanged exact persisted owner: this refusal can safely commit that shell.
        panel.retireUnsentPointGuidance(turn, input: input)
        try verifyRetiredPointShell(state: state, store: store, turn: turn, persisted: true)
    }

    private func verifyRetiredPointShell(state: AppState, store: MessageStore, turn: TurnPhaseCenter.Turn,
                                         persisted: Bool) throws {
        let session = try #require(turn.sessionID)
        let assistant = try #require(turn.assistantID)
        let row = try #require(store.messages(in: session).first { $0.id == assistant })
        #expect(!row.isStreaming && row.isFinished && !row.content.isEmpty)
        #expect(!store.streamingSessionIDs.contains(session))
        if case .failed = state.environment.turnPhases.phase(for: session) {} else {
            Issue.record("Unsent guided shell must end only its original failed phase")
        }
        let saved = try #require(state.databaseBridge.db.getMessagesBySession(sessionId: session)
            .first { $0.id == assistant })
        #expect(saved.isFinished == persisted)
        if persisted { #expect(saved.content == row.content) }
        else { #expect(saved.content.isEmpty) }
    }

    /// - Input: the mounted final host and current phase, before any physical start.
    /// - Output: earlier authorization can never grant the changed model's request.
    /// - What: use the actual R3 fence without faking a provider request-start event.
    /// - Dependencies: H05 owner admission and current mounted route capture.
    private func verifyPendingHostFence(_ host: OrdinaryTaskGuidanceHostInput, primary: RotationTarget,
                                        panel: ChatPanelView, state: AppState, store: MessageStore,
                                        bound: PreparedOrdinaryDirectHistory) throws {
        let phases = state.environment.turnPhases
        let fence = OrdinaryTaskGuidanceDispatchFence()
        try bound.admitDispatch(store: store, phases: phases)
        try fence.authorize(host, panel: panel, primary: primary, target: primary)
        state.selectedModel = "guidance-synthetic-second"
        try bound.admitDispatch(store: store, phases: phases)
        #expect(host.currentScope(panel: panel, primary: primary) == nil)
        #expect(throws: DirectRouteInvalidated.self) {
            try fence.authorize(host, panel: panel, primary: primary, target: primary)
        }
    }
}
#endif
