import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Scope for an already presented Git dialog, not a capability to run an operation.
package struct GitDialogOwner: Equatable {
    let scope: WorkspaceSceneSelectionScope
    let backendVisit: WorkspaceSceneBackendVisit
    let repositoryVisit: UUID
    let bridgeIdentity: ObjectIdentifier
    let storage: LocalCommandStorageStamp
}

/// Exact relationship established by an already existing local repository read.
struct GitRepositoryPresentationBinding {
    let root: String
    let workspacePath: String
    let backendVisit: WorkspaceSceneBackendVisit

    /// - Input: the retained root, selected workspace path, and live backend visit.
    /// - Output: true only for the source of the completed local read.
    /// - What: stale cached roots cannot enable a mutating dialog.
    /// - Dependencies: byte-exact path identity and the backend visit.
    func matches(root: String?, workspacePath: String?, backendVisit: WorkspaceSceneBackendVisit) -> Bool {
        self.backendVisit == backendVisit
            && WorkspaceSceneSelectionScope.sameBytes(self.root, root)
            && WorkspaceSceneSelectionScope.sameBytes(self.workspacePath, workspacePath)
    }
}

package struct PendingGitPresentation: Identifiable {
    package let id = UUID()
    let action: GitUIAction
    let owner: GitDialogOwner
}

/// Состояние Git правой панели: изменения, итоги чата, ветки, статус и подтверждения действий.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class GitPanelState {
    package var vcsChanges: [MimoVcsFileDiff] = []
    package var sessionGitTotals: SessionGitTotals = SessionGitTotals(additions: 0, deletions: 0)
    package var gitBranch: String = "main" {
        didSet {
            if !WorkspaceSceneSelectionScope.sameBytes(oldValue, gitBranch) { repositoryVisit = UUID() }
        }
    }
    package var gitBranches: [String] = []
    package var gitStatusMessage: String? = nil
    /// Set by slash commands (`/commit`, `/pr`, `/review`) to open the
    /// corresponding git dialog (E08, Раздел 5 п.13/15/16). ContentView
    /// presents one `.sheet(item:)` that switches on this value.
    var pendingPresentation: PendingGitPresentation?
    var repositoryBinding: GitRepositoryPresentationBinding?
    var repositoryVisit = UUID()
    package var gitRepositoryPath: String? = nil {
        didSet {
            if !WorkspaceSceneSelectionScope.sameBytes(oldValue, gitRepositoryPath) { repositoryVisit = UUID() }
        }
    }
    /// Число идущих git-операций; меняется только begin/endGitBusy.
    package var gitBusyCount: Int = 0
    /// Set when a project is opened and its database fails the open-time
    /// integrity check (E04, Раздел 8 п.48). ContentView offers to restore
    /// the latest auto-backup.
    package var projectIntegrityAlert: ProjectIntegrityAlert? = nil
    @ObservationIgnored package var projectIntegritySelection = UUID()

    /// DI-швы для headless-тестов: подменяют реальные git-процессы.
    @ObservationIgnored package var commitRunner: (@Sendable (String, String) async throws -> GitOperationResult)?
    @ObservationIgnored package var pushRunner: (@Sendable (String) async throws -> GitOperationResult)?

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: значения задаёт `AppState` и его расширения.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var vcsChanges: [MimoVcsFileDiff] {
        get { git.vcsChanges }
        set { git.vcsChanges = newValue }
    }
    package var sessionGitTotals: SessionGitTotals {
        get { git.sessionGitTotals }
        set { git.sessionGitTotals = newValue }
    }
    package var gitBranch: String {
        get { git.gitBranch }
        set { git.gitBranch = newValue }
    }
    package var gitBranches: [String] {
        get { git.gitBranches }
        set { git.gitBranches = newValue }
    }
    package var gitStatusMessage: String? {
        get { git.gitStatusMessage }
        set { git.gitStatusMessage = newValue }
    }
    var currentGitDialogOwner: GitDialogOwner? {
        let scope = workspaceSceneBackendSelection.scope
        guard scope.projectPath?.isEmpty == false, let generation = databaseBridge.db.startupReadReceipt,
              let storage = databaseBridge.db.localCommandStorageStamp(expectedGeneration: generation) else {
            return nil
        }
        return GitDialogOwner(scope: scope, backendVisit: workspaceSceneBackendVisit, repositoryVisit: git.repositoryVisit,
                              bridgeIdentity: ObjectIdentifier(databaseBridge), storage: storage)
    }

    var hasBoundGitRepository: Bool {
        git.repositoryBinding?.matches(root: gitRepositoryPath, workspacePath: selectedWorkspace?.path,
                                       backendVisit: workspaceSceneBackendVisit) == true
    }

    /// - Input: the result and exact owner captured by an existing local Git read.
    /// - Output: read provenance only, never an approval or an operation.
    /// - What: a stale refresh, foreign directory or unmatched root cannot be rebound to a new workspace.
    /// - Dependencies: byte-exact workspace path, current cached root and backend visit.
    func recordGitRepositoryBinding(root: String, workspacePath: String, backendVisit: WorkspaceSceneBackendVisit) {
        let binding = GitRepositoryPresentationBinding(root: root, workspacePath: workspacePath, backendVisit: backendVisit)
        guard binding.matches(root: gitRepositoryPath, workspacePath: selectedWorkspace?.path,
                              backendVisit: workspaceSceneBackendVisit) else { return }
        git.repositoryBinding = binding
    }

    var pendingGitPresentation: PendingGitPresentation? {
        get {
            guard let pending = git.pendingPresentation, pending.owner == currentGitDialogOwner,
                  pending.action == .openReviewDialog || hasBoundGitRepository else { return nil }
            return pending
        }
        set { git.pendingPresentation = newValue }
    }

    package var pendingGitAction: GitUIAction? {
        get { pendingGitPresentation?.action }
        set {
            guard let action = newValue, let owner = currentGitDialogOwner,
                  action == .openReviewDialog || hasBoundGitRepository else {
                pendingGitPresentation = nil
                return
            }
            pendingGitPresentation = PendingGitPresentation(action: action, owner: owner)
        }
    }
    package var gitRepositoryPath: String? {
        get { git.gitRepositoryPath }
        set { git.gitRepositoryPath = newValue }
    }
    package var gitBusyCount: Int {
        get { git.gitBusyCount }
        set { git.gitBusyCount = newValue }
    }
    package var projectIntegrityAlert: ProjectIntegrityAlert? {
        get { git.projectIntegrityAlert }
        set { git.projectIntegrityAlert = newValue }
    }
}
