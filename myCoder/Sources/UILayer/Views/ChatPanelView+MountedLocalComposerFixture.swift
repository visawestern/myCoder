#if DEBUG
import AppKit
import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Fixed opt-in fixture for installed SwiftUI State locations. Never provides
/// arbitrary command text, a provider, Git, runner or window admission.
@MainActor
package final class MountedLocalComposerFixture {
    package struct Draft: Equatable {
        package let text: String
        package let fileIDs: [UUID]
        package let fileNames: [String]
        package let imageIDs: [UUID]
        package let imagePayloads: [String]

        @MainActor init(panel: ChatPanelView) {
            text = panel.messageText
            fileIDs = panel.attachmentStore.attachedFiles.map(\.id)
            fileNames = panel.attachmentStore.attachedFiles.map(\.name)
            imageIDs = panel.attachmentStore.attachedImages.map(\.id)
            imagePayloads = panel.attachmentStore.attachedImages.map(\.base64)
        }
    }

    package struct Receipt {
        package let beforePlan: Draft
        package let afterPlan: Draft
        package let afterDraftInsertion: Draft
        package let modeBefore: String
        package let modeAfter: String
        package let rowsBefore: [String]
        package let rowsAfterDraft: [String]
        package let contextRequested: Bool
    }

    package enum Scenario {
        case standaloneCommands
        case projectMemory(nonempty: Bool)
        case projectContext(MountedProjectContextSnapshotFixture)
        case modelDrafts
        case ordinaryHarness(MountedOrdinaryHarnessFixture)
    }

    package struct ProjectContextReceipt {
        package let before: Draft
        package let after: Draft
        package let priorRows: [String]
    }

    package struct MemoryReceipt {
        package let submitted: String
        package let retainedDraft: String
        package let priorRows: [String]
    }

    package struct ModelDraftReceipt {
        package struct Hint {
            package let command: String
            package let expected: String
            package let actual: String?
            package let retained: Draft
        }
        package struct Insertion {
            package let command: String
            package let before: Draft
            package let after: Draft
        }
        package struct CustomInsertion {
            package let name: String
            package let before: Draft
            package let disabledOffered: Bool
            package let afterDisabled: Draft
            package let collisionOffered: Bool
            package let afterCollision: Draft
            package let staleOffered: Bool
            package let afterStale: Draft
            package let afterEnabled: Draft
            package let rejectedBefore: Draft
            package let rejectedAfter: Draft
            package let rejectionNotice: String?
            package let templateRemainedAbsent: Bool
        }
        package let hints: [Hint]
        package let insertions: [Insertion]
        package let custom: CustomInsertion
        package let envelope: MountedComposerEnvelopeFixture.Receipt
        package let rowsBefore: [String]
        package let rowsAfter: [String]
    }

    package static let retainedModelDraft = "Retained synthetic model draft"
    package static let argument = "synthetic plan argument"
    package static let memoryArgument = "Keep one synthetic label"
    /// - Input: exact UUID-named synthetic fixture namespace.
    /// - Output: its fixed nonexistent project child, normalized like a stored session.
    /// - What: creates no files and chooses no real project.
    /// - Dependencies: ChatSession.normalizedPath.
    package static func memoryProjectRoot(in namespace: URL) -> String {
        ChatSession.normalizedPath(namespace.appendingPathComponent("synthetic-memory-owner").path)
    }
    private let scenario: Scenario
    package var completedTaskForEnvelope: Task<Void, Never>?
    private let state: AppState
    private let bridge: DatabaseBridge
    private let expectedDefaults: UserDefaults
    private let generation: DatabaseStartupReadReceipt?
    private let sessionID: String
    private let namespace: URL
    private let registryNamespace: URL
    private var readMountedAction: (() -> Receipt?)?
    private var readMemoryAction: (() -> MemoryReceipt?)?
    private var readProjectContextAction: (() -> ProjectContextReceipt?)?
    private var readModelDraftAction: (() -> ModelDraftReceipt?)?
    private var readOrdinaryHarnessAction: (() -> MountedOrdinaryHarnessFixture.Receipt?)?
    private var consumed = false

    /// - Input: exact test AppState, in-memory bridge and synthetic session.
    /// - Output: unarmed fixture observing only the matching installed panel.
    /// - What: captures no global provider, account, path or action admission.
    /// - Dependencies: prepared generation and synthetic namespace.
    package init(state: AppState, bridge: DatabaseBridge, defaults: UserDefaults, sessionID: String,
                 scenario: Scenario = .standaloneCommands) {
        self.scenario = scenario
        self.state = state
        self.bridge = bridge
        self.expectedDefaults = defaults
        generation = bridge.db.startupReadReceipt
        self.sessionID = sessionID
        namespace = bridge.projectHomeDirectory
        registryNamespace = state.registryHomeDirectory
    }

    package var isReady: Bool {
        readMountedAction != nil || readMemoryAction != nil || readModelDraftAction != nil || readProjectContextAction != nil
            || readOrdinaryHarnessAction != nil
    }

    /// - Input: the installed view during ordinary body evaluation.
    /// - Output: deferred fixed test action, never executed during rendering.
    /// - What: observes only a matching synthetic non-provider composer.
    /// - Dependencies: exact in-memory fixture and mounted state.
    func capture(_ panel: ChatPanelView) {
        guard !consumed, matches(panel) else { return }
        switch scenario {
        case .standaloneCommands:
            readMountedAction = { [weak self] in
                guard let self, self.matches(panel) else { return nil }
                return self.exercise(panel)
            }
        case let .projectMemory(nonempty):
            readMemoryAction = { [weak self] in
                guard let self, self.matches(panel) else { return nil }
                return self.exerciseMemory(panel, nonempty: nonempty)
            }
        case .projectContext:
            readProjectContextAction = { [weak self] in
                guard let self, self.matches(panel) else { return nil }
                return self.exerciseProjectContext(panel)
            }
        case let .ordinaryHarness(source):
            readOrdinaryHarnessAction = { [weak self] in
                guard let self, self.matches(panel) else { return nil }
                return source.prepare(panel: panel)
            }
        case .modelDrafts:
            readModelDraftAction = { [weak self] in
                guard let self, self.matches(panel) else { return nil }
                return self.exerciseModelDrafts(panel)
            }
        }
    }

    /// - Input: explicitly opted-in test after matching layout.
    /// - Output: one fixed receipt or nil.
    /// - What: consumes once, outside body evaluation.
    /// - Dependencies: readMountedAction.
    package func runOnce() -> Receipt? {
        guard !consumed, let action = readMountedAction else { return nil }
        consumed = true
        readMountedAction = nil
        return action()
    }

    /// - Input: explicitly opted-in synthetic project-memory test.
    /// - Output: fixed local command receipt or nil.
    /// - What: consumes only its own captured memory action, without enabling any model route.
    /// - Dependencies: readMemoryAction.
    package func runMemoryOnce() -> MemoryReceipt? {
        guard !consumed, let action = readMemoryAction else { return nil }
        consumed = true
        readMemoryAction = nil
        return action()
    }

    /// - Input: explicitly opted-in synthetic model draft test.
    /// - Output: only the five fixed no-target hints and direct insertions.
    /// - What: consumes its matching fixture without a provider or model route.
    /// - Dependencies: readModelDraftAction.
    package func runModelDraftsOnce() -> ModelDraftReceipt? {
        guard !consumed, let action = readModelDraftAction else { return nil }
        consumed = true
        readModelDraftAction = nil
        return action()
    }

    /// - Input: exact fixed project context test.
    /// - Output: installed composer receipt after actual local /context send.
    /// - What: consume exactly once without enabling a model route.
    /// - Dependencies: readProjectContextAction.
    package func runProjectContextOnce() -> ProjectContextReceipt? {
        guard !consumed, let action = readProjectContextAction else { return nil }
        consumed = true
        readProjectContextAction = nil
        return action()
    }

    /// - Input: the admitted mounted synthetic ordinary harness closure.
    /// - Output: the exact non-network request preparation receipt once, or nil.
    /// - What: consumes the fixture action without dispatching from the UI.
    /// - Dependencies: MountedOrdinaryHarnessFixture.Receipt, readOrdinaryHarnessAction.
    package func runOrdinaryHarnessOnce() -> MountedOrdinaryHarnessFixture.Receipt? {
        guard !consumed, let action = readOrdinaryHarnessAction else { return nil }
        consumed = true
        readOrdinaryHarnessAction = nil
        return action()
    }

    /// - Input: fixture teardown.
    /// - Output: no retained mounted view.
    /// - What: releases the synthetic closure even after a failed test.
    /// - Dependencies: readMountedAction.
    package func clear() {
        consumed = true
        readMountedAction = nil
        readMemoryAction = nil
        readModelDraftAction = nil
        readProjectContextAction = nil
        readOrdinaryHarnessAction = nil
        if case let .projectContext(source) = scenario { source.releaseRead() }
    }

    /// - Input: candidate installed composer.
    /// - Output: true only for this opted-in in-memory state without Git/provider.
    /// - What: fails closed on owner, namespace, selection or route change.
    /// - Dependencies: exact bridge/generation, TestRunDetector and readiness.
    private func matches(_ panel: ChatPanelView) -> Bool {
        guard TestRunDetector.isRunningTests,
              ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1",
              ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1",
              AppLog.scopedTestLogDestination != nil, panel.appState === state,
              state.defaults === expectedDefaults, state.databaseBridge === bridge,
              (panel.messageStore.dbBridge as? DatabaseBridge) === bridge,
              state.environment.drafts.hasExplicitDatabaseOwner(bridge.db),
              bridge.db.isInMemory, bridge.db.dbPath == ":memory:", let generation,
              bridge.db.startupReadReceipt == generation, bridge.projectHomeDirectory == namespace,
              namespace.lastPathComponent.hasPrefix("mycoder-local-composer-fixture-"),
              namespace.deletingLastPathComponent().standardizedFileURL
                  == FileManager.default.temporaryDirectory.standardizedFileURL,
              state.registryHomeDirectory == registryNamespace,
              registryNamespace.lastPathComponent.hasPrefix("mycoder-test-home-"),
              registryNamespace.deletingLastPathComponent().standardizedFileURL
                  == FileManager.default.temporaryDirectory.standardizedFileURL,
              state.selectedSession?.id == sessionID, panel.messageStore.currentSessionID == sessionID,
              !state.settings.indexRepositories, !state.settings.indexNewFolders,
              !state.serverConnected, !state.isLoading, !state.isCompilingContext, panel.currentTask == nil,
              let owner = panel.commandPresentationOwner(), owner.scope.chatID == sessionID,
              owner.storage.generation == generation
        else { return false }
        switch scenario {
        case let .projectContext(source):
            return source.matches(state: state, owner: owner, namespace: namespace)
        case let .ordinaryHarness(source):
            return source.matches(panel: panel, namespace: namespace)
                && source.matches(scope: owner.scope)
        case .standaloneCommands, .modelDrafts:
            return state.selectedProviderID.isEmpty && state.selectedModel.isEmpty
                && state.selectedWorkspace == nil && state.selectedSession?.directory == ""
                && owner.scope.projectPath == nil
                && SessionContextLoader.gitDirectoryPath(workspacePath: nil, sessionDirectory: "") == nil
        case .projectMemory:
            let root = Self.memoryProjectRoot(in: namespace)
            // A fixed synthetic, nonexisting child. This minimal State mount
            // never installs the ordinary history/Git refresh observers.
            return state.selectedProviderID.isEmpty && state.selectedModel.isEmpty
                && !FileManager.default.fileExists(atPath: root)
                && state.selectedWorkspace?.id == root && state.selectedWorkspace?.path == root
                && state.selectedSession?.directory == root
                && owner.scope.projectID == root && owner.scope.projectPath == root
                && owner.scope.chatDirectory == root
        }
    }

    /// - Input: actual dispatch of the fixed /context command and live owner.
    /// - Output: an admitted metadata-only result; never a path/process fallback.
    /// - What: let the ordinary dispatcher apply/reject the exact synthetic response.
    /// - Dependencies: exact fixture owner and captured scenario.
    func workspaceSnapshot(_ path: String, action: SlashCommandAction,
                           owner: ComposerCommandPresentationOwner, panel: ChatPanelView) async throws -> CommandWorkspaceSnapshot? {
        guard action == .showContext, matches(panel), owner == panel.commandPresentationOwner() else { return nil }
        switch scenario {
        case .standaloneCommands where path.isEmpty:
            return try CommandWorkspaceSnapshot.read(path)
        case let .projectContext(source):
            return await source.read(path: path, owner: owner)
        default: return nil
        }
    }

    /// - Input: completion of the existing local snapshot dispatch task.
    /// - Output: a fixture-only completion count for the current synthetic case.
    /// - What: observe completion even when stale ownership rejects the response.
    /// - Dependencies: fixed projectContext scenario.
    func didFinishWorkspaceSnapshotDispatch() {
        if case let .projectContext(source) = scenario { source.recordDispatchFinished() }
    }

    /// - Input: the already matched mounted synthetic project composer.
    /// - Output: actual fixed command draft and attachment receipts around Send.
    /// - What: exercise local /context interception without submitting a model.
    /// - Dependencies: fixed synthetic attachments and mounted sendMessage.
    private func exerciseProjectContext(_ panel: ChatPanelView) -> ProjectContextReceipt {
        panel.attachmentStore.replaceFiles([FileInfo(name: "fixture.swift", type: .swift)])
        panel.attachmentStore.replaceImages([ClipboardImage(
            base64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQXQAAAAASUVORK5CYII=")])
        panel.messageText = "/context"
        let before = Draft(panel: panel)
        let rows = panel.messageStore.messages.map(\.id)
        panel.sendMessage()
        return .init(before: before, after: Draft(panel: panel), priorRows: rows)
    }

    /// - Input: exact synthetic project owner and one of two fixed local invocations.
    /// - Output: immediate composer receipt; the test then checks the actual stored result.
    /// - What: never calls context/Git, a provider, or arbitrary test-supplied command text.
    /// - Dependencies: existing sendMessage /remember interception.
    private func exerciseMemory(_ panel: ChatPanelView, nonempty: Bool) -> MemoryReceipt {
        let rows = panel.messageStore.messages.map(\.id)
        let text = nonempty ? "/remember " + Self.memoryArgument : "/remember"
        panel.messageText = text
        panel.sendMessage()
        return MemoryReceipt(submitted: text, retainedDraft: panel.messageText, priorRows: rows)
    }

    /// - Input: matching unconnected standalone composer with no pending draft.
    /// - Output: receipts from the actual five no-target shortcuts and Settings draft recipients.
    /// - What: fixed empty-target commands only; no actual model-bound send with arguments/attachments.
    /// - Dependencies: sendMessage no-target early return and real receiveCommand draft path.
    private func exerciseModelDrafts(_ panel: ChatPanelView) -> ModelDraftReceipt? {
        panel.draftComposerSessionID = sessionID
        guard panel.attachmentStore.attachedFiles.isEmpty, panel.attachmentStore.attachedImages.isEmpty else { return nil }
        let commands: [BuiltInSlashCommand] = [.explain, .fix, .refactor, .document, .debug]
        let initialRows = panel.messageStore.messages.map(\.id)
        var hints: [ModelDraftReceipt.Hint] = []
        var insertions: [ModelDraftReceipt.Insertion] = []
        for command in commands {
            guard matches(panel), panel.messageStore.messages.map(\.id) == initialRows,
                  panel.attachmentStore.attachedFiles.isEmpty, panel.attachmentStore.attachedImages.isEmpty else { return nil }
            state.shellActionNotice = nil
            panel.messageText = "/" + command.name
            // Existing interception returns with a hint before route selection.
            panel.sendMessage()
            let retained = Draft(panel: panel)
            hints.append(.init(command: command.name, expected: command.description,
                               actual: state.shellActionNotice, retained: retained))
            guard retained.text == "/" + command.name, state.shellActionNotice == command.description else { return nil }
        }
        panel.attachmentStore.replaceFiles([FileInfo(name: "fixture.swift", type: .swift)])
        panel.attachmentStore.replaceImages([ClipboardImage(
            base64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQXQAAAAASUVORK5CYII=")])
        for command in commands {
            guard matches(panel), let request = ComposerCommandRequest.settingsAction(for: command),
                  request.insertsDraft, panel.messageStore.messages.map(\.id) == initialRows else { return nil }
            panel.messageText = Self.retainedModelDraft
            let before = Draft(panel: panel)
            // The direct receiving path is the existing Settings insertion action,
            // not a synthetic key-window admission or subsequent Send.
            panel.receiveCommand(request)
            insertions.append(.init(command: command.name, before: before, after: Draft(panel: panel)))
        }
        guard matches(panel), panel.messageStore.messages.map(\.id) == initialRows,
              let custom = exerciseCustomDraft(panel),
              let envelope = MountedComposerEnvelopeFixture.exercise(panel, state: state, bridge: bridge,
                  defaults: expectedDefaults, namespace: namespace, sessionID: sessionID,
                  completedTask: completedTaskForEnvelope) else { return nil }
        return ModelDraftReceipt(hints: hints, insertions: insertions, custom: custom, envelope: envelope,
                                 rowsBefore: initialRows, rowsAfter: panel.messageStore.messages.map(\.id))
    }

    /// - Input: same installed synthetic composer retaining its attachment values.
    /// - Output: freshly enabled insertion, stale/disabled/collision and rejection receipts.
    /// - What: never loads a template, submits a custom invocation, or calls a rejected Settings action.
    /// - Dependencies: fixed CommandEntry metadata, actual refreshed Settings recipient and local rejection helper.
    private func exerciseCustomDraft(_ panel: ChatPanelView) -> ModelDraftReceipt.CustomInsertion? {
        let path = namespace.appendingPathComponent("synthetic-uncreated-template.md").path
        guard !FileManager.default.fileExists(atPath: path) else { return nil }
        let enabled = CommandEntry(id: "synthetic-custom-draft", name: "describe-topic", path: path)
        var disabled = enabled
        disabled.isEnabled = false
        let collision = CommandEntry(id: "synthetic-collision", name: "plan", path: path)
        panel.messageText = Self.retainedModelDraft
        let before = Draft(panel: panel)
        let disabledOffered = ComposerCommandRequest.refreshedCustomSettingsAction(
            offered: disabled, current: [disabled], isAvailable: { _ in true }) != nil
        let afterDisabled = Draft(panel: panel)
        let collisionOffered = ComposerCommandRequest.refreshedCustomSettingsAction(
            offered: collision, current: [collision], isAvailable: { _ in true }) != nil
        let afterCollision = Draft(panel: panel)
        let staleOffered = ComposerCommandRequest.refreshedCustomSettingsAction(
            offered: enabled, current: [enabled], isAvailable: { _ in false }) != nil
            || ComposerCommandRequest.refreshedCustomSettingsAction(
                offered: enabled, current: [disabled], isAvailable: { _ in true }) != nil
            || ComposerCommandRequest.refreshedCustomSettingsAction(
                offered: enabled, current: [], isAvailable: { _ in true }) != nil
        let afterStale = Draft(panel: panel)
        guard let request = ComposerCommandRequest.refreshedCustomSettingsAction(
            offered: enabled, current: [enabled], isAvailable: { _ in true }), request.insertsDraft else { return nil }
        // Only the fixed positive insertion is delivered; availability results
        // are deliberately fake metadata, never a template load or invocation.
        panel.receiveCommand(request)
        let afterEnabled = Draft(panel: panel)
        panel.messageText = "/describe-topic exact  retained argument\nnext line "
        let rejectedBefore = Draft(panel: panel)
        state.shellActionNotice = nil
        // The existing typed-unavailable branch uses this local rejection.
        // Do not enter Send or registry resolution in the synthetic test.
        panel.rejectUnavailableSlashCommand(enabled.name)
        return .init(name: enabled.name, before: before, disabledOffered: disabledOffered,
            afterDisabled: afterDisabled, collisionOffered: collisionOffered, afterCollision: afterCollision,
            staleOffered: staleOffered, afterStale: afterStale, afterEnabled: afterEnabled,
            rejectedBefore: rejectedBefore, rejectedAfter: Draft(panel: panel),
            rejectionNotice: state.shellActionNotice, templateRemainedAbsent: !FileManager.default.fileExists(atPath: path))
    }

    /// - Input: matching installed synthetic composer.
    /// - Output: before/after draft, attachments, mode and row receipt.
    /// - What: calls send only for two fixed local commands and direct draft-only insertion.
    /// - Dependencies: ready mounted state, sendMessage and receiveCommand.
    private func exercise(_ panel: ChatPanelView) -> Receipt {
        panel.draftComposerSessionID = sessionID
        panel.attachmentStore.replaceFiles([FileInfo(name: "fixture.swift", type: .swift)])
        panel.attachmentStore.replaceImages([ClipboardImage(
            base64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQXQAAAAASUVORK5CYII=")])
        let rowsBefore = panel.messageStore.messages.map(\.id)
        let modeBefore = state.agentMode.rawValue
        panel.messageText = "/plan " + Self.argument
        let before = Draft(panel: panel)
        panel.sendMessage()
        let planned = Draft(panel: panel)
        let modeAfter = state.agentMode.rawValue
        // Direct recipient only, not the key-window Settings envelope.
        panel.receiveCommand(.draft("/fix "))
        let inserted = Draft(panel: panel)
        let rowsAfterDraft = panel.messageStore.messages.map(\.id)
        // Only the explicit no-project branch reaches the real context
        // action without a local Git process. Never fabricate a repository.
        let contextRequested = matches(panel) && planned.text == Self.argument
            && modeAfter == AgentMode.plan.rawValue && state.agentMode == .plan
            && rowsBefore == rowsAfterDraft
        if contextRequested {
            panel.messageText = "/context"
            panel.sendMessage()
        }
        return Receipt(beforePlan: before, afterPlan: planned, afterDraftInsertion: inserted,
                       modeBefore: modeBefore, modeAfter: modeAfter, rowsBefore: rowsBefore,
                       rowsAfterDraft: rowsAfterDraft, contextRequested: contextRequested)
    }
}
#endif
