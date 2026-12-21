import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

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
    package var gitBranch: String = "main"
    package var gitBranches: [String] = []
    package var gitStatusMessage: String? = nil
    /// Set by slash commands (`/commit`, `/pr`, `/review`) to open the
    /// corresponding git dialog (E08, Раздел 5 п.13/15/16). ContentView
    /// presents one `.sheet(item:)` that switches on this value.
    package var pendingGitAction: GitUIAction? = nil
    package var gitRepositoryPath: String? = nil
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
    package var pendingGitAction: GitUIAction? {
        get { git.pendingGitAction }
        set { git.pendingGitAction = newValue }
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
