import SwiftUI

/// Captured ordinary UI presentation authority. This receipt is not an
/// action destination and cannot start an operation.
package enum WorkspaceActivePresentationReceipt: Equatable, Sendable {
    case direct
    case scene(ownerID: UUID, presentationID: UUID, localVisitID: UUID?,
               backendVisit: WorkspaceSceneBackendVisit, backendScope: WorkspaceSceneSelectionScope)
}

/// Модальные окна главного окна: поиск, удалённые подключения, новый
/// проект, git-диалоги и алерт повреждённой БД проекта. Вынесены из
/// `ContentView.body` (owner 2026-12-12): длинная цепочка модификаторов с
/// инлайн-Binding рискует type-check timeout компилятора.
@MainActor
package struct ContentViewPresentations: ViewModifier {
    @EnvironmentObject package var appState: AppState
    private let admission: @MainActor () -> WorkspaceActivePresentationReceipt?

    package init(admission: @escaping @MainActor () -> WorkspaceActivePresentationReceipt? = { .direct }) {
        self.admission = admission
    }

    /// - Input: главное окно.
    /// - Output: окно с шитами и алертом целостности БД.
    /// - What: показ модальных окон по флагам `AppState`.
    /// - Dependencies: `AppState`, `ProjectOpenIntegrity`.
    package func body(content: Content) -> some View {
        let captured = admission()
        return activeIntegrityAlert(activeSheets(content, captured: captured), captured: captured)
    }

    /// - Input: original window content and one captured presentation receipt.
    /// - Output: the same existing sheet chain with scoped bindings.
    /// - What: keeps every sheet on the same exact receipt captured by body.
    /// - Dependencies: activeFlag, activeItem and activeContent.
    private func activeSheets<PresentationContent: View>(_ content: PresentationContent,
                                                          captured: WorkspaceActivePresentationReceipt?) -> some View {
        let gitRequestID = appState.pendingGitPresentation?.id
        return content
            .sheet(isPresented: activeFlag($appState.showSearch, captured: captured)) {
                activeContent(captured) {
                    SearchPaletteView()
                        .environmentObject(appState)
                        .environment(appState.environment)
                        .environment(appState.uiServices)
                }
            }
            .sheet(isPresented: activeFlag($appState.showRemoteConnection, captured: captured)) {
                activeContent(captured) {
                    RemoteConnectionSheet()
                        .environmentObject(appState)
                        .environment(appState.environment)
                        .environment(appState.uiServices)
                }
            }
            .sheet(isPresented: activeFlag($appState.showMyCoderRemote, captured: captured)) {
                activeContent(captured) {
                    RemoteMyCoderPanel()
                        .environmentObject(appState)
                        .environment(appState.environment)
                        .environment(appState.uiServices)
                }
            }
            .sheet(isPresented: activeFlag($appState.showProjectCreation, captured: captured)) {
                activeContent(captured) {
                    NewProjectSheet()
                        .environmentObject(appState)
                        .environment(appState.environment)
                        .environment(appState.uiServices)
                }
            }
            // E08 (Раздел 5 п.13/15/16): slash commands open the real git dialogs
            // through a single app-state-driven sheet (works even when the right
            // panel is hidden).
            .sheet(item: gitItem(captured: captured, requestID: gitRequestID)) { request in
                activeContent(captured) {
                    GitActionSheet(action: request.action, requestID: request.id,
                                   isCurrent: { isCurrent(captured) && appState.currentGitDialogOwner == request.owner })
                        .environmentObject(appState)
                        .environment(appState.environment)
                        .environment(appState.uiServices)
                }
            }
    }

    /// - Input: the same sheet-wrapped content and original captured receipt.
    /// - Output: the existing scoped project-integrity alert.
    /// - What: the offer, restore action and dismissal use the same live receipt.
    /// - Dependencies: current admission and the existing ProjectOpenIntegrity guard.
    private func activeIntegrityAlert<PresentationContent: View>(_ content: PresentationContent,
                                                                  captured: WorkspaceActivePresentationReceipt?) -> some View {
        // E04 (Раздел 8 п.48): a corrupted project DB detected at open time
        // offers to restore the latest auto-backup.
        content.alert(
                L.t(AppLocalizationKey.locProjectDatabaseCorrupted),
                isPresented: Binding(
                    get: { isCurrent(captured) && appState.projectIntegrityAlert != nil },
                    set: { if !$0, isCurrent(captured) { appState.projectIntegrityAlert = nil } }
                ),
                presenting: isCurrent(captured) ? appState.projectIntegrityAlert : nil
            ) { alert in
                Button(L.t(AppLocalizationKey.locRestoreFromBackup)) {
                    Task { @MainActor in
                        guard isCurrent(captured) else { return }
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
                    if isCurrent(captured) { appState.projectIntegrityAlert = nil }
                }
            } message: { alert in
                Text(L.t(AppLocalizationKey.locIntegrityCheckFailed, alert.projectPath, alert.message))
            }
    }

    /// - Input: a receipt captured by this exact presentation body.
    /// - Output: true only if it remains the live scene/backend/visit.
    /// - What: a stale dismiss or alert click cannot mutate a peer's shared flag.
    /// - Dependencies: current admission closure and immutable receipt.
    private func isCurrent(_ captured: WorkspaceActivePresentationReceipt?) -> Bool {
        captured != nil && admission() == captured
    }

    /// - Input: an existing boolean presentation binding and exact receipt.
    /// - Output: false while mismatched and no stale writes into shared state.
    /// - What: preserves the original binding only for the admitted presentation.
    /// - Dependencies: isCurrent and original binding.
    private func activeFlag(_ original: Binding<Bool>, captured: WorkspaceActivePresentationReceipt?) -> Binding<Bool> {
        Binding(get: { isCurrent(captured) && original.wrappedValue },
                set: { value in
                    if isCurrent(captured) { original.wrappedValue = value }
                })
    }

    /// - Input: the live scene receipt and this exact Git sheet request.
    /// - Output: the matching item or no item; only it may be dismissed.
    /// - What: an old native dismissal cannot clear a same-owner replacement.
    /// - Dependencies: isCurrent and the original Git request ID.
    private func gitItem(captured: WorkspaceActivePresentationReceipt?,
                         requestID: UUID?) -> Binding<PendingGitPresentation?> {
        Binding(get: {
            guard isCurrent(captured), let requestID, let request = appState.pendingGitPresentation,
                  request.id == requestID else { return nil }
            return request
        }, set: { value in
            guard value == nil, isCurrent(captured), let requestID,
                  appState.pendingGitPresentation?.id == requestID else { return }
            appState.pendingGitPresentation = nil
        })
    }

    /// - Input: captured receipt and existing sheet content.
    /// - Output: the same content only for the still-current admitted scene.
    /// - What: stale/mismatched scene cannot mount an active sheet.
    /// - Dependencies: exact current admission.
    @ViewBuilder
    private func activeContent<Sheet: View>(_ captured: WorkspaceActivePresentationReceipt?,
                                           @ViewBuilder content: () -> Sheet) -> some View {
        if isCurrent(captured) { content() }
    }
}
