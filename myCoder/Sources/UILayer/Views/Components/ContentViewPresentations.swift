import SwiftUI

/// Модальные окна главного окна: поиск, удалённые подключения, новый
/// проект, git-диалоги и алерт повреждённой БД проекта. Вынесены из
/// `ContentView.body` (owner 2026-12-12): длинная цепочка модификаторов с
/// инлайн-Binding рискует type-check timeout компилятора.
package struct ContentViewPresentations: ViewModifier {
    @EnvironmentObject package var appState: AppState

    /// - Input: главное окно.
    /// - Output: окно с шитами и алертом целостности БД.
    /// - What: показ модальных окон по флагам `AppState`.
    /// - Dependencies: `AppState`, `ProjectOpenIntegrity`.
    package func body(content: Content) -> some View {
        content
            .sheet(isPresented: $appState.showSearch) {
                SearchPaletteView()
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
            }
            .sheet(isPresented: $appState.showRemoteConnection) {
                RemoteConnectionSheet()
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
            }
            .sheet(isPresented: $appState.showMyCoderRemote) {
                RemoteMyCoderPanel()
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
            }
            .sheet(isPresented: $appState.showProjectCreation) {
                NewProjectSheet()
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
            }
            // E08 (Раздел 5 п.13/15/16): slash commands open the real git dialogs
            // through a single app-state-driven sheet (works even when the right
            // panel is hidden).
            .sheet(item: $appState.pendingGitAction) { action in
                GitActionSheet(action: action)
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
            }
            // E04 (Раздел 8 п.48): a corrupted project DB detected at open time
            // offers to restore the latest auto-backup.
            .alert(
                L.t(AppLocalizationKey.locProjectDatabaseCorrupted),
                isPresented: Binding(
                    get: { appState.projectIntegrityAlert != nil },
                    set: { if !$0 { appState.projectIntegrityAlert = nil } }
                ),
                presenting: appState.projectIntegrityAlert
            ) { alert in
                Button(L.t(AppLocalizationKey.locRestoreFromBackup)) {
                    Task { @MainActor in
                        let selection = appState.git.projectIntegritySelection
                        guard alert.isCurrent(selection) else { return }
                        do {
                            let restored = try alert.restoreIfCurrent(
                                selection, using: ProjectOpenIntegrity.restoreLatestBackup(projectPath:homeDirectory:)
                            )
                            appState.gitStatusMessage = restored == nil
                                ? L.t(AppLocalizationKey.locNoBackupFound)
                                : L.t(AppLocalizationKey.locDatabaseRestored)
                        } catch {
                            appState.gitStatusMessage = L.t(AppLocalizationKey.locRestoreFailed, error.localizedDescription)
                        }
                    }
                }
                Button(L.t(AppLocalizationKey.locIgnore), role: .cancel) {
                    appState.projectIntegrityAlert = nil
                }
            } message: { alert in
                Text(L.t(AppLocalizationKey.locIntegrityCheckFailed, alert.projectPath, alert.message))
            }
    }
}
