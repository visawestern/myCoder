import AppKit
import Foundation
import Combine
import SwiftUI
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
fileprivate final class OriginalStrategyButtonReceipts {
    private weak var marker: NSView?
    private var action: PrimitiveButtonStyleConfiguration?
    private(set) var controlID: String?
    var port: MountedControlReceiptPort {
        .init { [weak self] id, marker, action, _ in
            guard id == "composer.queue" || id == "composer.send" else { return }
            self?.controlID = id
            self?.marker = marker
            self?.action = action
        }
    }

    func mounted(in window: NSWindow) -> Bool {
        guard let marker, marker.window === window, let content = window.contentView,
              marker.isDescendant(of: content), !marker.isHiddenOrHasHiddenAncestor,
              marker.bounds.width > 1, marker.bounds.height > 1 else { return false }
        return true
    }

    func actualAction(in window: NSWindow) -> PrimitiveButtonStyleConfiguration? {
        mounted(in: window) ? action : nil
    }
}

@MainActor
fileprivate final class OriginalStrategyFixtureBacking: WorkspacePanelVisibilityBacking {
    var showGoal = false
    var consoleVisible = false
    var showTerminal = false
    func activateConsole(_ control: LayoutState.ConsoleActivation) {}
}

fileprivate final class OriginalStrategyOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
@Suite("Mounted genuine composer original strategy admission", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_ORIGINAL_STRATEGY_COMPOSER"] == "1"
           && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeOriginalStrategyComposerAdmissionTests {
    enum Scenario: String, Sendable, CaseIterable {
        case affirmativeBusy, affirmativeIdle, question, returnedChat, ignoredInsert, rewrittenInsert, postPublicationRevisit, disabled
        var accepts: Bool { self == .affirmativeBusy || self == .affirmativeIdle || self == .postPublicationRevisit }
        var deniesInsertion: Bool { self == .returnedChat || self == .ignoredInsert || self == .rewrittenInsert }
        var busy: Bool { self != .affirmativeIdle }
    }

    @Test("Real native composer send or queue binds genuine origin and exact mounted owner before atomic insertion",
          arguments: Scenario.allCases)
    func actualQueueAdmission(scenario: Scenario) async throws {
        try #require(TestRunDetector.isRunningTests)
        let fixture = try Fixture(scenario: scenario)
        defer { fixture.db.disconnectForReset() }
        let mounted = try Mount(fixture)
        defer { mounted.close() }
        try await wait(mounted) {
            fixture.visibility.livePresentationID != nil && mounted.receipts.mounted(in: mounted.window)
        }
        try #require(fixture.currentState().presentation != nil)
        #expect(mounted.receipts.controlID == (scenario.busy ? "composer.queue" : "composer.send"))
        if scenario == .disabled {
            #expect(mounted.receipts.actualAction(in: mounted.window) == nil)
            #expect(fixture.task == nil)
            #expect(fixture.store.tasks(for: fixture.chat.id).isEmpty)
            return
        }
        let action = try #require(mounted.receipts.actualAction(in: mounted.window))
        action.trigger()
        let task = try #require(fixture.task)
        #expect(fixture.submissions == 1 && fixture.stops == 0)
        #expect(fixture.captured == (scenario != .question))
        #expect(fixture.registered == scenario.accepts)
        if scenario.deniesInsertion {
            #expect(fixture.draft == task.text && fixture.clearCount == 0)
            #expect(fixture.store.tasks(for: fixture.chat.id).isEmpty)
            #expect(fixture.bridge.expectedTasks(sessionId: fixture.chat.id).isEmpty)
            return
        }
        if scenario == .postPublicationRevisit {
            #expect(fixture.draft == "Successor draft" && fixture.clearCount == 0 && fixture.reentered)
        } else {
            #expect(fixture.draft.isEmpty && fixture.clearCount == 1)
        }
        #expect(fixture.store.tasks(for: fixture.chat.id).first?.id == task.id)
        let receipt = try fixture.consume(task)
        #expect((receipt != nil) == scenario.accepts)
        if let receipt {
            #expect(receipt.taskID == task.id)
            let active = try #require(fixture.store.task(id: task.id))
            let current = try fixture.db.isOriginalStrategyReplanTaskCurrent(receipt.witness,
                owner: fixture.owner(task), task: active)
            #expect(current)
        }
        let running = try #require(fixture.store.task(id: task.id))
        #expect(fixture.store.originalStrategyReplans.consume(task: running, owner: fixture.owner(task), database: fixture.bridge) == nil)
        #expect(fixture.store.tasks(for: fixture.sibling.id).isEmpty)
        #expect(!mounted.window.isKeyWindow && !mounted.window.isMainWindow)
    }

    @MainActor private final class Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: ExpectedTaskStore
        let chat: ChatSession
        let sibling: ChatSession
        let workspace: Workspace
        let scope: OrdinaryStoredHistoryScope
        let persisted: ComposerLaunchStorageWitness
        let sceneID = UUID()
        let visibility: WorkspacePanelVisibilityPresentation
        let selection: WorkspaceSceneSelectionPresentation
        let scenario: Scenario
        var visit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)
        var feedVisit = UUID()
        var draft: String
        var captured = false
        var registered = false
        var task: ExpectedTask?
        var submissions = 0
        var stops = 0
        var clearCount = 0
        var reentered = false
        var publicationObservation: AnyCancellable?

        init(scenario: Scenario) throws {
            let scratch = try #require(AppLog.scopedTestLogDestination)
            let manager = DatabaseManager.createInMemory()
            try #require(manager.isInMemory && manager.dbPath == ":memory:")
            let root = "/synthetic/mounted-original-strategy"
            let workspace = Workspace(id: root, name: "Synthetic", path: root)
            let chat = ChatSession(id: "synthetic-original", title: "Original", directory: root,
                modelID: "synthetic-model", providerID: "synthetic-provider")
            let sibling = ChatSession(id: "synthetic-sibling", title: "Sibling", directory: root,
                modelID: "synthetic-model", providerID: "synthetic-provider")
            try manager.insertProject(id: root, name: "Synthetic", path: root)
            for session in [chat, sibling] {
                try manager.insertSession(id: session.id, projectId: root, title: session.title, directory: root,
                    modelId: session.modelID, providerId: session.providerID)
            }
            let connection = try #require(manager.db)
            if scenario == .ignoredInsert {
                try connection.run("CREATE TRIGGER fixture_ignore_original BEFORE INSERT ON expected_tasks BEGIN SELECT RAISE(IGNORE); END")
            } else if scenario == .rewrittenInsert {
                try connection.run("CREATE TRIGGER fixture_rewrite_original AFTER INSERT ON expected_tasks BEGIN UPDATE expected_tasks SET text='rewritten original' WHERE id=NEW.id; END")
            }
            let generation = try #require(manager.startupReadReceipt)
            let scope = try manager.readOrdinaryHistoryScope(sessionID: chat.id, expectedDirectory: root,
                expectedGeneration: generation)
            let persisted = try manager.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil, expectedGeneration: generation)
            let bridge = DatabaseBridge(db: manager, projectHomeDirectory: scratch.deletingLastPathComponent())
            self.db = manager
            self.bridge = bridge
            self.store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
            self.chat = chat
            self.sibling = sibling
            self.workspace = workspace
            self.scope = scope
            self.persisted = persisted
            self.scenario = scenario
            self.draft = scenario == .question ? "Why start from scratch instead of reuse?" : "пересмотри и скорректируй план"
            self.visibility = WorkspacePanelVisibilityPresentation(ownerID: sceneID, primaryBacking: OriginalStrategyFixtureBacking())
            self.selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge,
                initial: .init(workspace: workspace, session: chat))
            if scenario == .postPublicationRevisit {
                publicationObservation = store.$tasksBySessionID.dropFirst().sink { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.reentered else { return }
                        self.reentered = true
                        self.revisit()
                        self.draft = "Successor draft"
                    }
                }
            }
        }

        func currentState() -> OriginalStrategyReplanComposerState {
            let backend = WorkspaceSceneSelectionSnapshot(workspace: workspace, session: chat)
            let presentation = ComposerCommandPresentationOwner.capture(sceneID: sceneID, scene: selection,
                panel: visibility, backend: backend, backendVisit: visit, feedVisitID: feedVisit,
                bridge: bridge, feedBridge: bridge)
            return .init(database: bridge, store: store, selected: chat, workspace: workspace, feedSessionID: chat.id,
                presentation: presentation, agentMode: .build, contextMode: .orchestrator,
                holdsQueuedMessage: false, draftText: draft, draftHasAttachments: false,
                providerID: "synthetic-provider", modelID: "synthetic-model")
        }

        /// Same production genuine-submit adapter and before-clear atomic admission.
        /// The fixture stops before actual host assessment or worker transport.
        func submit() {
            ComposerHumanSendAdmission.submit { origin in
                submissions += 1
                let pending = ExpectedTask(sessionID: chat.id, text: draft)
                let receipt = OriginalStrategyReplanComposerAdmission.capture(task: pending, origin: origin,
                    plainRequest: !draft.hasPrefix("/"), state: currentState())
                captured = receipt != nil
                task = pending
                let original = ExpectedTaskIntakeLogic.isOriginalStrategyRequest(
                    source: origin == .composerHuman ? .directComposerHuman : .queuedOrAPI,
                    plain: !draft.hasPrefix("/"), queuedEdit: false, hasAttachments: false,
                    mode: .orchestrator, agentMode: .build, text: draft)
                if original {
                    if scenario == .returnedChat { revisit() }
                    registered = OriginalStrategyReplanComposerAdmission.admit(receipt, task: pending,
                        currentState: { self.currentState() }, clearOriginalDraft: { self.clearDraft() })
                } else {
                    store.add(pending)
                    clearDraft()
                }
            }
        }

        private func clearDraft() {
            clearCount += 1
            draft = ""
        }

        private func revisit() {
            let prior = visit
            selection.observeBackend(.init(workspace: workspace, session: sibling), sceneID: sceneID, bridge: bridge, isPrimary: true)
            selection.observeBackend(.init(workspace: workspace, session: chat), sceneID: sceneID, bridge: bridge, isPrimary: true)
            visit = .init(projectOwnershipEpoch: prior.projectOwnershipEpoch, chatOwnershipEpoch: prior.chatOwnershipEpoch + 2)
            feedVisit = UUID()
        }

        func owner(_ task: ExpectedTask) -> ExpectedTaskChildOwner {
            .init(scope: scope, persisted: persisted, taskID: task.id, authoredText: task.text,
                createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970),
                route: .init(providerID: "synthetic-provider", modelID: "synthetic-model"))
        }

        func consume(_ task: ExpectedTask) throws -> OriginalStrategyReplanConsent? {
            let owner = owner(task)
            let claim = try #require(store.claimAssessment(task, owner: owner))
            defer { store.finishAssessment(task.id, claim: claim) }
            let assessing = try #require(store.task(id: task.id))
            try #require(store.update(id: task.id, sessionID: task.sessionID, expected: assessing, owner: owner) {
                _ = ExpectedTaskStatusLogic.transition(&$0, to: .runningParallel)
            })
            let running = try #require(store.task(id: task.id))
            return store.originalStrategyReplans.consume(task: running, owner: owner, database: bridge)
        }
    }

    @MainActor private struct Surface: SwiftUI.View {
        let fixture: Fixture
        let receipts: OriginalStrategyButtonReceipts
        var body: some SwiftUI.View {
            SendStopButton(isLoading: fixture.scenario.busy, canSend: fixture.scenario != .disabled,
                onSend: fixture.submit, onStop: { fixture.stops += 1 },
                appearance: .init(theme: .dark, language: .english), controlReceipt: receipts.port)
                .frame(width: 180, height: 80)
                .environment(\.interfaceFontScale, 1)
                .background {
                    WorkspacePanelVisibilityWindowAttachment(owner: fixture.visibility, selection: fixture.selection)
                        .frame(width: 0, height: 0)
                }
        }
    }

    @MainActor private final class Mount {
        let receipts = OriginalStrategyButtonReceipts()
        let host: NSHostingView<Surface>
        let window: NSWindow

        init(_ fixture: Fixture) throws {
            _ = NSApplication.shared
            let screens = NSScreen.screens
            try #require(!screens.isEmpty)
            let frame = NSRect(x: -20_000, y: -20_000, width: 240, height: 120)
            try #require(screens.allSatisfy { !$0.frame.intersects(frame) })
            host = NSHostingView(rootView: Surface(fixture: fixture, receipts: receipts))
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = OriginalStrategyOffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                                      backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                window.orderBack(nil)
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                             && !window.isKeyWindow && !window.isMainWindow)
            } catch {
                close()
                throw error
            }
        }

        func layout() {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private func wait(_ mount: Mount, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mount.layout()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
