#if DEBUG
import AppKit
import Combine
import Foundation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class PointQualityOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The mounted native owner, its actual Point compiler and fake physical
/// transport share the production terminal delivery and internal reviewer.
/// Never opens a real provider, foreground window, or user project.
@MainActor
@Suite("G-A6 actual mounted Point/Orchestrator terminal and reviewer", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GUIDANCE_COMPOSER"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedPointQualityReviewTests {
    private enum Scenario: String, CaseIterable, Sendable {
        case pointWithoutPlan, pointEngineering, pointStalePlan, orchestratorRussian, orchestratorThai, staleBefore, staleDuring, staleAtStatusClear
        var isEngineering: Bool { self == .pointEngineering || self == .pointStalePlan }
        var mode: ContextMode { self == .pointWithoutPlan || isEngineering ? .pointContext : .orchestrator }
        var prompt: String {
            if isEngineering { return "Plan the fix for the Swift code" }
            return self == .orchestratorThai ? "ช่วยระดมความคิดเรื่องทางเลือก" : "Давай обсудим идеи дизайна"
        }
        var answer: String {
            if isEngineering { return "First, inspect the affected regression module." }
            return self == .orchestratorThai ? "ตัวเลือกหนึ่ง" : "Первый вариант дизайна."
        }
        var expectedReviewCount: Int { self == .pointWithoutPlan || self == .staleBefore ? 0 : 1 }
        var noteExpected: Bool { self == .pointEngineering || self == .orchestratorRussian || self == .orchestratorThai }
    }

    private struct Fixture {
        let state: AppState
        let store: MessageStore
        let chat: ChatSession
        let foreign: ChatSession
        let probe: MountedOrdinaryPartialFailureProbe
        let panel: ChatPanelView
        let window: PointQualityOffscreenWindow
    }

    @Test("Exact mounted compiler → fake physical request → real terminal → actual reviewer; stale exact owner retires",
          arguments: Scenario.allCases)
    private func actualReview(scenario: Scenario) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("mounted-point-quality")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-ordinary-partial-fixture-point-quality-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(home: home, defaults: defaults, mode: scenario.mode)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let plan: EngineeringPlanFixture?
        if scenario.isEngineering {
            let chat = try #require(state.selectedSession)
            let connection = try #require(state.databaseBridge.db.db)
            plan = try EngineeringPlanFixture(sql: connection, root: chat.directory)
        } else { plan = nil }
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

    private func makeState(home: URL, defaults: TestDefaults, mode: ContextMode) async throws -> AppState {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: home)
        let env = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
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
        let workspace = Workspace(id: path, name: "Synthetic point review project", path: path)
        try database.insertProject(id: path, name: workspace.name, path: path)
        state.projectRegistryEntries = [registered]
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        let sessions = ["A", "B"].map { label in
            ChatSession(id: "point-review-" + label + "-" + UUID().uuidString, title: label, directory: path,
                        contextModeRaw: mode.rawValue)
        }
        for chat in sessions {
            try database.insertSession(id: chat.id, projectId: path, title: chat.title, directory: path)
        }
        state.sessions = sessions
        state.selectedSession = sessions[0]
        let provider = LocalProviderConfig(id: "point-review-" + UUID().uuidString, kind: .strata,
            host: "127.0.0.1", port: 1, models: ["synthetic-point", "synthetic-review"])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = provider.id
        state.selectedModel = provider.models[0]
        state.agentMode = .plan
        env.internalModels.replaceAll([InternalModelRef(providerID: provider.id, modelID: provider.models[1])])
        state.contextMode = mode
        try #require(state.effectiveContextMode == mode && state.appLanguage == .english)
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
        let window = PointQualityOffscreenWindow(contentRect: frame, styleMask: [.borderless],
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

    /// An applicable plan resides in the same retained in-memory namespace as
    /// the actual selected project; the only tool file is private and synthetic.
    private final class EngineeringPlanFixture {
        let sql: Connection
        let nodes: String
        let file: URL
        static let observedText = "let fixtureRegressionValue = 17"

        init(sql: Connection, root: String) throws {
            self.sql = sql
            let revisions = ProjectTableNamespace.tableName(projectID: root, base: "spec_tz_revisions")
            nodes = ProjectTableNamespace.tableName(projectID: root, base: "spec_nodes")
            let edges = ProjectTableNamespace.tableName(projectID: root, base: "spec_edges")
            let project = URL(fileURLWithPath: root, isDirectory: true)
            file = project.appendingPathComponent("Fixture.swift")
            try Self.observedText.write(to: file, atomically: false, encoding: .utf8)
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
        let input: PointTaskGuidanceDispatchInput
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
            contextMode: prepared.collectionMode, capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]))
        let timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let preflight = try #require(panel.makePointTaskGuidancePreflight(prepared: prepared, prompt: prompt,
            instruction: legacy, initialPlainComposer: true, capturedDate: Date(timeIntervalSince1970: 0),
            timeZone: timeZone))
        let compiled = SendContextPreparationLogic.prepare(message: prompt, records: [],
            projectPath: prepared.capturedProjectRoot, isEnabled: true,
            systemPrompt: preflight.instruction.text, language: .english)
        let ordered = await PointMaterialPreparation.prepare(compiled, previous: [])
        let context = ordered.preparation
        let pack = try #require(context.pack)
        let parts = SendContextPreparationLogic.contextParts(context)
        let now = Date()
        let snapshot = PointRequestSnapshot(requestID: prepared.messageID, userID: human,
            assistantID: prepared.assistantID, mode: prepared.collectionMode, recordedAt: now,
            sessionID: f.chat.id, projectRoot: prepared.capturedProjectRoot, prompt: prompt,
            materials: ordered.materials, sources: [], omitted: pack.manifest.dropped.count)
        f.store.update(id: human, in: f.chat.id) { row in
            row.parts = MessagePartsBuilder.displayParts(text: prompt, images: []) + parts
            row.contextSummary = SendContextPreparationLogic.summary(context)
            row.sendInfo = prepared.earlySendInfo
            row.sendInfo?.recordedContextCollection = .init(mode: prepared.collectionMode,
                enteredPointCollection: true, observedAt: now)
            row.sendInfo?.pointRequest = snapshot
        }
        let notice = context.warning.map(TurnNoticeBuilder.warningNotice)
        if let notice { f.store.append(notice, to: f.chat.id) }
        let turn = f.state.beginGeneration(sessionID: f.chat.id, assistantID: prepared.assistantID, awaitingDispatch: true)
        let report = ContextAssemblyReport(entries: [], summary: "Synthetic real compiler fixture", durationMilliseconds: 1)
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: report)
        let input = try #require(preflight.bindCompilation(preparation: context, snapshot: snapshot,
            rawPrompt: prompt, modelText: context.modelText, parts: parts, knownNotice: notice, report: report,
            panel: panel, turn: turn))
        let wire = ChatHistoryBuilder.messages(systemPrompt: preflight.instruction.text, priorTurns: [],
            userText: context.modelText, parts: MessagePartsBuilder.build(text: context.modelText, files: [], images: []))
        let request = TurnRequest(messages: wire, model: primary.model, tools: preflight.nativeTools,
            toolMessageStyle: preflight.nativeTools == nil ? .text : .native)
        return .init(predecessor: predecessor, contextMode: contextMode, turn: turn, input: input, request: request, primary: primary)
    }

    @MainActor
    private final class PhysicalProbe {
        let fixture: Fixture
        let bound: Bound
        let fence = PointTaskGuidanceDispatchFence()
        let candidate = ChatCompletionCandidate()
        let engineState = DirectTurnEngineState()
        var count = 0
        var answer: String { engineState.finalText }
        init(_ fixture: Fixture, _ bound: Bound) { self.fixture = fixture; self.bound = bound }

        func authorize(_ actual: TurnRequest) throws -> Int {
            #expect(actual.tools == bound.request.tools)
            if count == 0 { #expect(actual.messages == bound.request.messages) }
            else {
                #expect(Array(actual.messages.prefix(bound.request.messages.count)) == bound.request.messages)
                let results = actual.messages.filter { $0.role == "tool" }
                #expect(results.count == 1 && results.first?.content.contains(EngineeringPlanFixture.observedText) == true)
            }
            try fence.authorize(bound.input, panel: fixture.panel, turn: bound.turn, primary: bound.primary,
                target: bound.primary, instruction: bound.input.preflight.instruction,
                nativeTools: actual.tools, modelText: bound.input.modelText)
            count += 1
            return count
        }

        func receive(_ event: TurnEvent) async {
            let phases = fixture.state.environment.turnPhases
            if case .requestStarted = event {
                fence.observeRequestStarted(turn: bound.turn, phases: phases)
                candidate.observeDispatchedPointGuidance(bound.input, turn: bound.turn, physicallyStarted: fence.physicallyStarted)
            }
            guard let assistantID = bound.turn.assistantID else { return }
            await fixture.panel.reduceEngineEvent(event, assistantID: assistantID, sessionID: fixture.chat.id,
                projectRoot: fixture.chat.directory, isProjectless: false, state: engineState, turn: bound.turn)
        }
    }

    private struct FakePointTransport: ChatTransport {
        let probe: PhysicalProbe
        let answer: String
        let engineering: Bool
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let iteration = try await probe.authorize(request)
            return AsyncThrowingStream { out in
                out.yield(.requestStarted)
                if engineering && iteration == 1 {
                    out.yield(.toolCall(NativeToolCall(id: "fixture-read", name: "read_file",
                        arguments: #"{"path":"Fixture.swift"}"#)))
                    out.yield(.finish(reason: "tool_calls"))
                } else {
                    out.yield(.text(answer))
                    out.yield(.finish(reason: "stop"))
                }
                out.finish()
            }
        }
    }

    /// A physical read of exactly the test's own file; all other fixture calls denied.
    /// The actual TurnEngine and native panel reducer publish its observed result.
    private actor FixtureTools: TurnToolExecuting, TurnApprovalGate {
        let file: URL?
        private(set) var reads = 0
        init(file: URL?) { self.file = file }
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            guard file != nil, tool == "read_file", arguments == ["path": "Fixture.swift"] else {
                Issue.record("Fixture must not approve another tool/read")
                return .deny(reason: "Synthetic fixture")
            }
            return .allow
        }
        func execute(_ call: WebToolCall) async -> String {
            guard let file, call.name == "read_file", call.arguments == ["path": "Fixture.swift"], reads == 0 else {
                Issue.record("Fixture must not execute a foreign or repeated tool")
                return "Error: denied"
            }
            do {
                let answer = try String(contentsOf: file, encoding: .utf8)
                reads += 1
                return answer
            } catch {
                Issue.record("Fixture file read failed")
                return "Error: failed"
            }
        }
    }

    private func complete(_ f: Fixture, bound: Bound, plan: EngineeringPlanFixture?, scenario: Scenario) async throws -> ChatCompletionCandidate {
        let probe = PhysicalProbe(f, bound)
        let tools = FixtureTools(file: plan?.file)
        let engine = TurnEngine(transport: FakePointTransport(probe: probe, answer: scenario.answer,
            engineering: scenario.isEngineering), executor: tools, approvals: tools)
        let completed = try await engine.run(bound.request) { event in await probe.receive(event) }
        let readCount = await tools.reads
        try #require(completed == .finalAnswer && probe.count == (scenario.isEngineering ? 2 : 1) && probe.fence.physicallyStarted)
        try #require(readCount == (scenario.isEngineering ? 1 : 0))
        try #require(probe.answer == scenario.answer)
        try #require(probe.candidate.dispatchedGuidance != nil)
        let saved = f.panel.commitOpenAIDirectReply(for: bound.turn, terminal: .finished) { row in
            row.content = probe.answer
            row.parts = f.panel.mergedDisplayParts(existing: row.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                timeline: probe.engineState.timelineParts, answer: probe.answer))
        }
        try #require(saved)
        ChatCompletionCandidate.$current.withValue(probe.candidate) {
            f.panel.recordCompletion(bound.turn)
        }
        try #require(probe.candidate.turn == bound.turn)
        try #require(f.state.environment.turnPhases.phase(for: f.chat.id) == .finished)
        return probe.candidate
    }

    @MainActor
    private final class ReviewerProbe {
        var count = 0
        let fixture: Fixture
        let bound: Bound
        let scenario: Scenario
        let plan: EngineeringPlanFixture?
        init(_ fixture: Fixture, _ bound: Bound, _ scenario: Scenario, plan: EngineeringPlanFixture?) {
            self.fixture = fixture; self.bound = bound; self.scenario = scenario; self.plan = plan
        }
        func staleCompiled() {
            let userID = bound.input.expected.request.userID
            fixture.store.update(id: userID, in: fixture.chat.id) { row in
                row.parts = [.text(row.content), .compiledContext("Replaced compiler source")]
            }
        }
        func complete(_ request: SpecCompletionRequest) throws -> String {
            count += 1
            #expect(request.messages.map { $0.role } == ["system", "user"])
            let system = request.messages.first?.content ?? ""
            let user = request.messages.last?.content ?? ""
            let profile = scenario.isEngineering ? "atomic-task-planning" : "brainstorm"
            #expect(system.contains("Captured review profile: " + profile))
            #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
            #expect(system.contains("Keep the JSON keys and types exactly as shown"))
            if scenario.isEngineering {
                #expect(system.contains("Do not demand implementation when the requested deliverable is a design or plan."))
                #expect(user.contains("Check Swift regression") && user.contains("Define the regression test"))
                #expect(user.contains("EXECUTED TOOLS (host-recorded facts)") && user.contains(EngineeringPlanFixture.observedText))
                #expect(user.contains("read_file") && user.contains("-> OK"))
            } else {
                #expect(system.contains("Do not demand implementation or tests for an ideas-only task."))
            }
            #expect(user.contains("LATEST GENUINE HUMAN REQUEST (answer language):\n" + scenario.prompt))
            #expect(user.contains(scenario.answer))
            if scenario == .staleDuring { staleCompiled() }
            if scenario == .pointStalePlan { try plan?.restoreAfterEdit() }
            if scenario == .staleAtStatusClear {
                fixture.state.environment.console.store.setStatus(sessionID: fixture.chat.id, "Reviewing synthetic fixture")
            }
            if scenario.isEngineering {
                return #"{"score":30,"findings":["Read the fixture"],"missing":["Define the regression test"],"requiresUser":false,"reason":"The requested plan is incomplete."}"#
            }
            return scenario == .orchestratorThai
                ? #"{"score":30,"findings":[],"missing":["เสนอทางเลือกอื่น"],"requiresUser":false,"reason":"ยังไม่มีทางเลือก"}"#
                : #"{"score":30,"findings":[],"missing":["Предложить ещё вариант"],"requiresUser":false,"reason":"Нужны альтернативы"}"#
        }
    }

    private func runMountedReview(_ f: Fixture, plan: EngineeringPlanFixture?, scenario: Scenario) async throws {
        let bound = try await bind(f, prompt: scenario.prompt)
        defer { _ = f.state.endGeneration(bound.turn, phase: .cancelled) }
        let candidate = try await complete(f, bound: bound, plan: plan, scenario: scenario)
        guard case .retained(let typed)? = candidate.dispatchedGuidance else {
            Issue.record("Actual mounted completed attempt did not retain its typed physical proof")
            return
        }
        let source = LegacyQualityReviewOwner(turn: bound.turn, predecessor: bound.predecessor,
            contextMode: bound.contextMode, agentMode: bound.input.preflight.provisional.authored.pending.scope.agentMode,
            bridge: ObjectIdentifier(f.state.databaseBridge), dispatchedGuidance: typed)
        let observed = try #require(f.panel.legacyQualityReviewObservation(owner: source, sessionID: f.chat.id, request: scenario.prompt))
        #expect(observed.capturedReview?.receipt.recommendation.recommendedProfile == (scenario.isEngineering ? .atomicTaskPlanning : .brainstorm))
        if scenario.isEngineering {
            #expect(observed.planItems.map { $0.id } == ["P01"])
            #expect(observed.planItems.first?.acceptanceCriteria == ["Define the regression test"])
            #expect(observed.planSourceIdentity != nil && observed.toolEvidence.contains(EngineeringPlanFixture.observedText))
        } else { #expect(observed.planItems.isEmpty && observed.planSourceIdentity == nil) }
        let stamp = try #require(f.state.databaseBridge.db.localCommandStorageStamp(expectedGeneration: bound.predecessor.storage.generation))
        let probe = ReviewerProbe(f, bound, scenario, plan: plan)
        let model = try #require(f.state.environment.internalModels.models.first)
        let expectedProvider = model.providerID
        let expectedModel = model.modelID
        let transport = OwnedQualityReviewTransport(routeResolver: { ref in
            #expect(ref.providerID == expectedProvider && ref.modelID == expectedModel)
            return .openAICompatible(baseURL: "https://review-fixture.invalid/v1", apiKey: nil,
                model: expectedModel, providerID: expectedProvider)
        }, completer: { request in try await probe.complete(request) })
        if scenario.isEngineering { NoStopOrderStore.setOrdered(sessionID: f.chat.id) }
        if scenario == .staleBefore { probe.staleCompiled() }
        // Real synchronous status publisher reenters the exact host just as the verdict begins publication.
        var observedClear = false
        let logObservation = f.state.environment.console.store.$statusBySession.sink { statuses in
            MainActor.assumeIsolated {
                if scenario == .staleAtStatusClear, probe.count == 1,
                   statuses[f.chat.id] == nil, !observedClear {
                    observedClear = true
                    probe.staleCompiled()
                }
            }
        }
        defer { logObservation.cancel() }
        let chainHeld = await f.panel.runAnswerQualityGate(sessionID: f.chat.id, request: scenario.prompt, depth: 0,
            completedTurn: candidate.turn, predecessor: bound.predecessor, contextMode: bound.contextMode,
            agentMode: bound.input.preflight.provisional.authored.pending.scope.agentMode,
            bridge: ObjectIdentifier(f.state.databaseBridge), dispatchedGuidance: candidate.dispatchedGuidance,
            reviewTransport: transport)
        #expect(probe.count == scenario.expectedReviewCount)
        #expect(observedClear == (scenario == .staleAtStatusClear))
        #expect(chainHeld == (scenario != .pointWithoutPlan))
        let snapshot = try f.state.databaseBridge.db.readOrdinaryStoredHistory(owner: bound.predecessor.owner,
            expectedStorage: bound.predecessor.storage, includeOrdinaryWireLedger: true)
        #expect(snapshot.recordedTurns.isEmpty)
        #expect(snapshot.entries.filter { $0.record.role == "user" }.map { $0.record.content } == [scenario.prompt])
        #expect(snapshot.entries.filter { $0.record.role == "assistant" }.map { $0.record.content } == [scenario.answer])
        let notes = snapshot.entries.filter { $0.record.role == "system" && $0.record.content.contains("Quality review:") }
        #expect(notes.count == (scenario.noteExpected ? 1 : 0))
        if scenario.noteExpected { #expect(notes.first?.record.content.contains("Follow-up proposed, not dispatched.") == true) }
        #expect(try f.state.databaseBridge.db.getMessagesBySession(sessionId: f.foreign.id).isEmpty)
        #expect(f.state.databaseBridge.db.localCommandStorageStamp(expectedGeneration: bound.predecessor.storage.generation) == stamp)
    }
}
#endif
