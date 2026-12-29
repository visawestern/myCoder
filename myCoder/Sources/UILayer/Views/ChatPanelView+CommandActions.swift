import AppKit
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension Notification.Name {
    static let composerCommand = Notification.Name("myCoder.composerCommand")
}

enum ComposerCommandRequest: Equatable {
    case draft(String)
    case run(BuiltInSlashCommand)

    /// - Input: the explicitly picked built-in command.
    /// - Output: an insert-only draft, a local action, or no Settings action for /goal.
    /// - What: model-bound commands never send merely by being picked in Settings.
    /// - Dependencies: the same closed local action set used by the composer.
    static func settingsAction(for command: BuiltInSlashCommand) -> Self? {
        guard command != .goal else { return nil }
        return canRunFromSettings(command) ? .run(command) : .draft("/" + command.name + " ")
    }

    /// - Input: a built-in proposed for immediate local handling.
    /// - Output: false for model-bound commands and incomplete argument-required commands.
    /// - What: narrow Settings Run to existing local flows and their existing approval gates.
    /// - Dependencies: BuiltInSlashCommand.
    static func canRunFromSettings(_ command: BuiltInSlashCommand) -> Bool {
        command != .remember && BuiltInSlashCommand.isLocalInput("/" + command.name)
    }

    /// - Input: a Settings row for a user-owned slash command.
    /// - Output: its unexpanded invocation, or nil when not eligible.
    /// - What: preserve the ability to supply an argument before the user sends.
    /// - Dependencies: exactly the registered command name and disabled state.
    static func settingsAction(forCustom command: CommandEntry) -> Self? {
        let invocation = "/" + command.name
        guard command.isEnabled, BuiltInSlashCommand(rawValue: command.name) == nil,
              SlashCommandRegistry.parse(invocation)?.name == command.name else { return nil }
        return .draft(invocation + " ")
    }

    var insertsDraft: Bool {
        if case .draft = self { return true }
        return false
    }
}

struct ComposerCommandEnvelope {
    let originSceneID: UUID
    let backendVisit: WorkspaceSceneBackendVisit
    let action: ComposerCommandRequest

    /// - Input: exact receiving scene and current backend visit.
    /// - Output: the original action only for its unchanged owner and visit.
    /// - What: deny cross-scene and A-to-B-to-A deliveries.
    /// - Dependencies: WorkspaceSceneBackendVisit.
    func request(for sceneID: UUID?, currentVisit: WorkspaceSceneBackendVisit) -> ComposerCommandRequest? {
        guard sceneID == originSceneID, currentVisit == backendVisit else { return nil }
        return action
    }
}

/// A passive stamp for delayed output, never permission to invoke a command.
struct ComposerCommandPresentationOwner: Equatable {
    let sceneID: UUID
    let attachmentID: UUID
    let localVisitID: UUID?
    let scope: WorkspaceSceneSelectionScope
    let backendVisit: WorkspaceSceneBackendVisit
    let feedVisitID: UUID
    let bridgeIdentity: ObjectIdentifier
    let storage: LocalCommandStorageStamp

    /// - Input: the post-write stamp from this exact owner's storage transaction.
    /// - Output: a receipt preserving every scene, chat and connection identity.
    /// - What: let a legitimate first write create its existing memory table without discarding the reply.
    /// - Dependencies: LocalCommandStorageStamp and exact owner equality.
    func replacingStorage(with stamp: LocalCommandStorageStamp) -> Self {
        Self(sceneID: sceneID, attachmentID: attachmentID, localVisitID: localVisitID,
             scope: scope, backendVisit: backendVisit, feedVisitID: feedVisitID,
             bridgeIdentity: bridgeIdentity, storage: stamp)
    }

    /// - Input: existing scene admission, view/feed epochs, and app/feed database bridges.
    /// - Output: a snapshot for a live exact presentation on one prepared DB connection.
    /// - What: reject missing, foreign or stale scene and storage owners without granting action rights.
    /// - Dependencies: WorkspaceSceneSelectionPresentation and the prepared database receipt.
    @MainActor
    static func capture(sceneID: UUID?, scene: WorkspaceSceneSelectionPresentation?,
                        panel: WorkspacePanelVisibilityPresentation?, backend: WorkspaceSceneSelectionSnapshot,
                        backendVisit: WorkspaceSceneBackendVisit, feedVisitID: UUID,
                        bridge: DatabaseBridge, feedBridge: DatabaseBridge?) -> Self? {
        guard let sceneID, let panel, let attachmentID = panel.livePresentationID,
              feedBridge === bridge, let generation = bridge.db.startupReadReceipt,
              WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: scene, sceneID: sceneID,
                  panel: panel, backend: backend, bridge: bridge),
              let storage = bridge.db.localCommandStorageStamp(expectedGeneration: generation) else { return nil }
        return .init(sceneID: sceneID, attachmentID: attachmentID,
            localVisitID: panel.isPrimaryBacked ? nil : scene?.selection?.visitID,
            scope: backend.scope, backendVisit: backendVisit, feedVisitID: feedVisitID,
            bridgeIdentity: ObjectIdentifier(bridge), storage: storage)
    }
}

extension AppState {
    /// - Input: the current native key window (including an attached review sheet).
    /// - Output: its exact admitted workspace scene, or nil.
    /// - What: neither auxiliary windows nor a foreign backend become command destinations.
    /// - Dependencies: NSApp and WorkspaceSceneActionAdmissionRegistry.
    func composerCommandSceneID() -> UUID? {
        guard let keyWindow = NSApp?.keyWindow else { return nil }
        return workspaceSceneActionAdmission.activeBackendSceneID(for: keyWindow.sheetParent ?? keyWindow, state: self)
    }

    /// - Input: Explicitly selected text.
    /// - Output: Request in this window only.
    /// - What: Stage a command without submitting it.
    /// - Dependencies: NotificationCenter.
    func prepareCommandDraft(_ text: String) {
        requestComposerCommand(.draft(text))
    }

    /// - Input: Settings action.
    /// - Output: Local command delivered to this composer.
    /// - What: Close the overlay and target the presenting window.
    /// - Dependencies: AppEnvironment.
    func requestComposerCommand(_ request: ComposerCommandRequest) {
        guard let sceneID = composerCommandSceneID() else { return }
        let envelope = ComposerCommandEnvelope(originSceneID: sceneID, backendVisit: workspaceSceneBackendVisit,
                                               action: request)
        showSettings = false
        NotificationCenter.default.post(name: .composerCommand, object: environment,
                                        userInfo: ["envelope": envelope])
    }
}

extension ChatPanelView {
    /// - Input: this mounted scene and its currently selected feed.
    /// - Output: a passive exact receipt for delayed command output or confirmation.
    /// - What: compare ownership bytes and lifecycle epochs without granting command access.
    /// - Dependencies: scene attachment, backend visit and MessageStore.
    func commandPresentationOwner() -> ComposerCommandPresentationOwner? {
        let chat = messageStore.currentSessionID
        guard WorkspaceSceneSelectionScope.sameBytes(chat, appState.selectedSession?.id),
              appState.canModifyWorkspaceChat(chat), SubagentChatAccessLogic.canCompose(appState.selectedSession) else {
            return nil
        }
        return ComposerCommandPresentationOwner.capture(
            sceneID: passiveScrollSceneID, scene: composerCommandSceneSelection, panel: workspacePanelVisibility,
            backend: appState.workspaceSceneBackendSelection, backendVisit: appState.workspaceSceneBackendVisit,
            feedVisitID: messageStore.partsHydrationVisitID, bridge: appState.databaseBridge,
            feedBridge: messageStore.dbBridge as? DatabaseBridge)
    }

    /// - Input: captured owner and whether an existing confirmation requires the active scene.
    /// - Output: false after an ownership change, detach or cancellation.
    /// - What: prevent stale UI results and approvals; this never authorizes execution.
    /// - Dependencies: commandPresentationOwner and the existing native admission.
    func presentsCommandResult(for owner: ComposerCommandPresentationOwner, requireActiveScene: Bool = false) -> Bool {
        !Task.isCancelled && commandPresentationOwner() == owner
            && (!requireActiveScene || appState.composerCommandSceneID() == owner.sceneID)
    }

    /// - Input: Request from this window's settings overlay.
    /// - Output: A draft or an immediate local action.
    /// - What: Keep existing messages, attachments and unsent drafts private.
    /// - Dependencies: MessageStore and sendMessage.
    func receiveCommand(_ request: ComposerCommandRequest) {
        guard !appState.isLoading, !appState.isCompilingContext,
              appState.canModifyWorkspaceChat(messageStore.currentSessionID ?? appState.selectedSession?.id),
              SubagentChatAccessLogic.canCompose(appState.selectedSession) else {
            appState.shellActionNotice = CommandActionCopy.busy.text(appState.appLanguage == .russian)
            return
        }
        switch request {
        case .draft(let text):
            messageText = text + (messageText.isEmpty ? "" : "\n" + messageText)
        case .run(let command):
            guard ComposerCommandRequest.canRunFromSettings(command) else { return }
            let saved = messageText
            messageText = "/" + command.name
            sendMessage()
            messageText = saved
        }
    }

    /// - Input: Current conversation.
    /// - Output: Plain summary, without a history compaction marker.
    /// - What: Include recent turns even when the thread is too short to compact.
    /// - Dependencies: ConversationCompactionLogic, summaryTransport.
    func summarizeVisibleConversation() {
        let chat = messageStore.currentSessionID
        let history = ConversationCompactionLogic.historyForModel(messageStore.messages)
        let ru = appState.appLanguage == .russian
        guard !history.isEmpty else {
            appState.shellActionNotice = CommandActionCopy.empty.text(ru)
            return
        }
        guard !isCompacting, let owner = commandPresentationOwner() else { return }
        let route = currentRoute()
        guard supportsLocalHistoryCompaction(route) else {
            appState.shellActionNotice = CommandActionCopy.chooseModel.text(ru)
            return
        }
        let transport = summaryTransport(for: route, sessionID: chat)
        let budget = ConversationCompactionLogic.summaryTranscriptTokenBudget(contextWindowTokens: selectedContextLimit)
        let prompt = ConversationCompactionLogic.summaryPrompt(messages: history, maxTokens: budget)
        isCompacting = true
        Task { @MainActor in
            defer { isCompacting = false }
            do {
                let text = try await transport(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
                guard presentsCommandResult(for: owner) else { return }
                guard !text.isEmpty else { throw ConversationSummarizerError.emptySummary }
                messageStore.append(Message(role: .assistant, content: text, isFinished: true), to: chat)
            } catch {
                guard presentsCommandResult(for: owner) else { return }
                appState.shellActionNotice = SecretRedactor.redact(error.localizedDescription)
            }
        }
    }

    /// - Input: Local workspace command.
    /// - Output: Repository dialog or contextual information.
    /// - What: Check the actual repository off the UI thread and drop stale results.
    /// - Dependencies: GitRepository, TestRunnerDetector, SlashCommandDispatcher.
    func dispatchWorkspaceCommand(_ action: SlashCommandAction) {
        guard let owner = commandPresentationOwner() else { return }
        let path = owner.scope.projectPath ?? ""
        let files = attachmentStore.attachedFiles.map(\.name)
        Task { @MainActor in
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try CommandWorkspaceSnapshot.read(path)
                }.value
                guard presentsCommandResult(for: owner) else { return }
                guard snapshot.root != nil || action == .showContext else {
                    appState.shellActionNotice = CommandActionCopy.git.text(appState.appLanguage == .russian)
                    return
                }
                if let root = snapshot.root {
                    appState.gitRepositoryPath = root
                    appState.gitBranch = snapshot.branch ?? ""
                    appState.recordGitRepositoryBinding(root: root, workspacePath: path, backendVisit: owner.backendVisit)
                    appState.vcsChanges = GitRepository.toVcsFileDiffs(snapshot.changes)
                    appState.sessionGitTotals = SessionContextLoader.gitTotals(vcsFiles: appState.vcsChanges, sessionSummary: nil)
                }
                let context = SlashDispatchContext(
                    hasGitRepo: snapshot.root != nil, hasRemote: snapshot.remote, branch: snapshot.branch,
                    modelID: appState.effectiveSelectedModel(), providerID: appState.selectedProviderID,
                    agentMode: SessionSendLogic.sendMode(for: appState.agentMode),
                    workspacePath: path, testRunner: snapshot.runner, changedFileCount: snapshot.changes.count)
                for effect in SlashCommandDispatcher.effects(for: action, context: context) {
                    if case .appendAssistantMessage(let summary) = effect {
                        if action == .showContext {
                            let suffix = files.isEmpty ? "" : "\n• " + files.joined(separator: ", ")
                            applySlashEffect(.appendAssistantMessage(summary + suffix))
                        }
                    } else if effect != .clearInput { applySlashEffect(effect) }
                }
            } catch {
                guard presentsCommandResult(for: owner) else { return }
                appState.shellActionNotice = SecretRedactor.redact(error.localizedDescription)
            }
        }
    }

    /// Applies a slash-command effect to real app state (E08, Раздел 5 п.12-16).
    /// - Input: `effect` — SlashEffect
    /// - Output: нет
    /// - What: Applies a slash-command effect to real app state (E08, Раздел 5 п.12-16).
    /// - Dependencies: `SlashEffect`, `Message`
    package func applySlashEffect(_ effect: SlashEffect) {
        switch effect {
        case .setAgentMode(let mode):
            switch mode {
            case "plan": appState.agentMode = .plan
            case "compose": appState.agentMode = .compose
            default: appState.agentMode = .build
            }
        case .appendAssistantMessage(let text):
            messageStore.append(Message(role: .assistant, content: text, isFinished: true))
        case .openGitAction(let uiAction):
            appState.pendingGitAction = uiAction
        case .injectInstruction(let instruction):
            messageText = instruction
        case .clearInput:
            messageText = ""
        }
    }
}

private struct CommandWorkspaceSnapshot {
    let root: String?
    var remote = false
    var branch: String?
    var runner: String?
    var changes: [GitLocalFileChange] = []

    /// - Input: A project folder, possibly empty.
    /// - Output: Git state and the detected test command.
    /// - What: Probe only the requested project, never the process working directory.
    /// - Dependencies: GitRepository.
    static func read(_ path: String) throws -> Self {
        guard !path.isEmpty else { return Self(root: nil) }
        let runner = TestRunnerDetector.detect(in: path)
        do {
            let root = try GitRepository.repositoryRoot(for: path)
            return try Self(root: root, remote: !GitRepository.remotes(in: root).isEmpty,
                            branch: GitRepository.currentBranch(in: root), runner: runner,
                            changes: GitRepository.workingTreeChanges(in: root))
        } catch GitCommandError.notARepository { return Self(root: nil, runner: runner) }
    }
}
