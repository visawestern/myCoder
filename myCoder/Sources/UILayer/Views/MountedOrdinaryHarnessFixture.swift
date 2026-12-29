#if DEBUG
import Foundation
import MyCoderCore
import MyCoderServices

/// A fixed, non-network harness observation attached to an installed synthetic
/// composer. The route is resolved from the mounted selection and an explicit
/// in-memory local provider; it never accesses a provider credential or sends.
@MainActor
package final class MountedOrdinaryHarnessFixture {
    package struct Request {
        package let prompt: String
        package let instruction: TurnDelivery.Instruction
        package let messages: [DirectChatMessage]
    }
    package struct Receipt {
        package let route: SendRoute
        package let requests: [Request]
        package let history: [ChatHistoryBuilder.Turn]
        package let workingDirectory: String
        package let isProject: Bool
    }

    package static let providerID = "synthetic-mounted-ordinary-provider"
    package static let modelID = "synthetic-mounted-ordinary-model"
    private let namespace: URL
    private let explicitRead: URL
    private let sessionID: String
    private let hasHistory: Bool
    private let selectedProject: Bool
    private let continuationPrompt: String

    /// - Input: exact synthetic namespace, direct-child fixture, owner, scenario and test-authored prompt.
    /// - Output: a read-only unarmed fixture.
    /// - What: permits only empty/prior projectless history or the synthetic registered project.
    /// - Dependencies: none.
    package init(namespace: URL, explicitRead: URL, sessionID: String,
                 hasHistory: Bool = true, selectedProject: Bool = false, continuationPrompt: String) {
        self.namespace = namespace
        self.explicitRead = explicitRead
        self.sessionID = sessionID
        self.hasHistory = hasHistory
        self.selectedProject = selectedProject
        self.continuationPrompt = continuationPrompt
    }

    /// - Input: actual installed synthetic panel and its namespace.
    /// - Output: whether the same owner, selection and fixed non-network route still match.
    /// - What: preserves the original standalone checks and admits only the direct-child registered project.
    /// - Dependencies: exact workspace selection and in-memory registry facts.
    func matches(panel: ChatPanelView, namespace candidate: URL) -> Bool {
        let state = panel.appState
        // Verify the lexical child before resolving any selected project path.
        guard candidate == namespace, explicitRead.isFileURL, namespace.isFileURL,
              explicitRead.deletingLastPathComponent().standardizedFileURL.path.utf8
                .elementsEqual(namespace.standardizedFileURL.path.utf8),
              explicitRead.lastPathComponent == "explicit-read" else { return false }
        let expectedRoot = selectedProject ? ChatSession.normalizedPath(explicitRead.path) : nil
        if let expectedRoot {
            let directChild = ChatSession.normalizedPath(namespace.path) + "/explicit-read"
            var isDirectory: ObjCBool = false
            guard expectedRoot.utf8.elementsEqual(directChild.utf8),
                  FileManager.default.fileExists(atPath: expectedRoot, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return false }
        }
        let ownedSelection: Bool
        if let expectedRoot {
            ownedSelection = state.selectedWorkspace?.id.utf8.elementsEqual(expectedRoot.utf8) == true
                && state.selectedWorkspace?.path.utf8.elementsEqual(expectedRoot.utf8) == true
                && state.selectedSession?.directory.utf8.elementsEqual(expectedRoot.utf8) == true
                && state.projectRegistryEntries.filter {
                    !$0.isArchived && $0.id.utf8.elementsEqual(expectedRoot.utf8)
                        && $0.path.utf8.elementsEqual(expectedRoot.utf8)
                }.count == 1
        } else {
            ownedSelection = state.selectedWorkspace == nil && state.selectedSession?.directory == ""
        }
        return ownedSelection && state.selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true
            && panel.messageStore.currentSessionID == sessionID
            && state.selectedProviderID == Self.providerID
            && state.effectiveSelectedModel() == Self.modelID
            && state.customProviders.isEmpty && state.serverProviders.isEmpty
            && state.agentMode == .plan && state.effectiveContextMode == .normal
    }

    /// - Input: current exact scene owner, already admitted by the existing composer guard.
    /// - Output: true only for its expected synthetic projectless or registered-project scope.
    /// - What: never authorizes a different project/chat or infers a root from HOME.
    /// - Dependencies: WorkspaceSceneSelectionScope.sameBytes and the fixed fixture root.
    func matches(scope: WorkspaceSceneSelectionScope) -> Bool {
        guard WorkspaceSceneSelectionScope.sameBytes(scope.chatID, sessionID) else { return false }
        if selectedProject {
            let root = ChatSession.normalizedPath(explicitRead.path)
            return WorkspaceSceneSelectionScope.sameBytes(scope.projectID, root)
                && WorkspaceSceneSelectionScope.sameBytes(scope.projectPath, root)
                && WorkspaceSceneSelectionScope.sameBytes(scope.chatDirectory, root)
        }
        return scope.projectID == nil && scope.projectPath == nil
            && WorkspaceSceneSelectionScope.sameBytes(scope.chatDirectory, "")
            && SessionContextLoader.gitDirectoryPath(workspacePath: nil, sessionDirectory: "") == nil
    }

    /// - Input: installed matching synthetic panel.
    /// - Output: fixed real ordinary harness and exact local request history, without sending.
    /// - What: preserves actual selected route and passes only the chosen synthetic working root.
    /// - Dependencies: ChatPanelView.turnInstruction, SendRouteResolver and actual stored feed.
    func prepare(panel: ChatPanelView) -> Receipt? {
        guard matches(panel: panel, namespace: namespace) else { return nil }
        let state = panel.appState
        let provider = LocalProviderConfig(id: Self.providerID, kind: .strata,
                                           host: "127.0.0.1", port: 1, models: [Self.modelID])
        let route = SendRouteResolver.route(selectedProviderID: state.selectedProviderID,
            selectedModel: state.effectiveSelectedModel(), serverConnected: false, isACP: false,
            customProviders: [], localProviders: [provider])
        guard route == .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: Self.modelID) else { return nil }
        let history = panel.messageStore.messages(in: sessionID).map {
            ChatHistoryBuilder.Turn(role: panel.roleString($0.role), content: $0.content, isFinished: $0.isFinished)
        }
        let expectedHistory = hasHistory ? ["Synthetic previous question", "Synthetic previous answer"] : []
        guard history.map(\.content) == expectedHistory else { return nil }
        // The selected-project branch uses the same session-owned cwd as production.
        // Projectless fixtures use their injected namespace, never the user's actual HOME.
        let workingDirectory = selectedProject ? state.toolWorkingDirectory(forSession: sessionID) : namespace.path
        let readPath = selectedProject ? ChatSession.normalizedPath(explicitRead.path) : explicitRead.path
        if selectedProject && !workingDirectory.utf8.elementsEqual(readPath.utf8) { return nil }
        let explicitPrompt = "Please list the explicitly requested fixture directory " + readPath
        let prompts = selectedProject ? [explicitPrompt] : ["status", continuationPrompt, explicitPrompt]
        let requests = prompts.map { prompt in
            let instruction = ChatPanelView.turnInstruction(route: route,
                userRules: "SYNTHETIC_OWNER_RULE", toolRoot: workingDirectory, isProject: selectedProject,
                agentMode: state.agentMode, message: prompt, localPlan: nil,
                priorTurns: history, archive: state.environment.promptArchive,
                contextLimitTokens: 128_000, contextMode: state.effectiveContextMode,
                homeDirectory: namespace)
            let messages = ChatHistoryBuilder.messages(systemPrompt: instruction.text,
                priorTurns: history, userText: prompt)
            return Request(prompt: prompt, instruction: instruction, messages: messages)
        }
        return Receipt(route: route, requests: requests, history: history,
                       workingDirectory: workingDirectory, isProject: selectedProject)
    }
}
#endif
