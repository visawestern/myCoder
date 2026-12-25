import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// The ordinary scene center when its explicit local selection differs from
/// the shared active backend. This mounts only the existing bounded saved
/// history browser, never a composer, ordinary active feed or action panel.
@MainActor
package struct WorkspaceReadOnlySceneCenter: View {
    let selectionOwner: WorkspaceSceneSelectionPresentation
    let panelOwner: WorkspacePanelVisibilityPresentation
    let historyOwner: WorkspacePassiveVisualHistoryPresentation
    let sceneID: UUID
    let bridge: DatabaseBridge
    let snapshot: WorkspaceSceneSelectionSnapshot
    let language: AppLanguage

    private struct ReadIdentity: Equatable, Sendable {
        let visitID: UUID
        let sourceRevision: UUID
        let presentationID: UUID
    }

    private struct MountedRead {
        let selection: WorkspaceSceneSelectionPresentation.Selection
        let identity: ReadIdentity
        let request: PassiveVisualHistoryRequest
    }

    @State private var mountedRead: MountedRead?
    @State private var failedIdentity: ReadIdentity?

    /// - Input: the exact scene owners, bridge, selected snapshot and explicit language.
    /// - Output: read-only ordinary center without active action controls.
    /// - What: requires the already-mounted scene owners; creates no backend or message store.
    /// - Dependencies: scene selection and bounded passive history browser.
    package init(selectionOwner: WorkspaceSceneSelectionPresentation,
                 panelOwner: WorkspacePanelVisibilityPresentation, historyOwner: WorkspacePassiveVisualHistoryPresentation,
                 sceneID: UUID, bridge: DatabaseBridge, snapshot: WorkspaceSceneSelectionSnapshot, language: AppLanguage) {
        self.selectionOwner = selectionOwner
        self.panelOwner = panelOwner
        self.historyOwner = historyOwner
        self.sceneID = sceneID
        self.bridge = bridge
        self.snapshot = snapshot
        self.language = language
    }

    private var readIdentity: ReadIdentity? {
        guard let selected = selectionOwner.selection,
              selectionOwner.isCurrent(selected, sceneID: sceneID, bridge: bridge),
              selected.snapshot.scope == snapshot.scope,
              selectionOwner.ownerID == sceneID, panelOwner.ownerID == sceneID,
              historyOwner.ownerID == sceneID,
              let presentationID = panelOwner.livePresentationID,
              selected.snapshot.scope.chatID != nil else { return nil }
        return .init(visitID: selected.visitID, sourceRevision: selected.sourceRevision,
                     presentationID: presentationID)
    }

    package var body: some View {
        let expected = readIdentity
        return VStack(alignment: .leading, spacing: 0) {
            if let label = snapshot.chatTitle ?? snapshot.projectTitle, !label.isEmpty {
                Text(verbatim: label)
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }
            if let mountedRead, isCurrent(mountedRead) {
                PassiveVisualHistoryBrowser(request: mountedRead.request, showsClose: false,
                                            presentationLanguage: language) {
                    isCurrent(mountedRead)
                }
                .id(mountedRead.request.id)
            } else {
                status
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: expected) { refreshRead(expected: expected) }
        .onDisappear {
            if mountedRead?.identity == expected { releaseRead() }
        }
    }

    private var status: some View {
        let label = snapshot.scope.chatID == nil
            ? AppLocalization.string(forEnglish: "Select a chat", language: language)
            : PassiveVisualHistoryLabels.text(readIdentity == nil || failedIdentity == readIdentity
                                               ? .unavailable : .loading, language: language)
        return Text(label)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// - Input: current exact displayed local scene selection and native receipt.
    /// - Output: a request for that selected chat's existing saved-history browser.
    /// - What: never creates an active feed or changes the backend selection.
    /// - Dependencies: prepared scene-local visual source and selection receipt.
    private func refreshRead(expected: ReadIdentity?) {
        guard !Task.isCancelled, readIdentity == expected else { return }
        releaseRead()
        failedIdentity = nil
        guard let identity = expected else { return }
        guard let selected = selectionOwner.selection,
              let scope = selectionOwner.visualScope(for: selected, sceneID: sceneID, bridge: bridge,
                                                      displayGeneration: UUID()),
              let source = historyOwner.source(sceneID: sceneID, bridge: bridge),
              let visualSelection = historyOwner.select(scope: scope, sceneID: sceneID, bridge: bridge) else {
            failedIdentity = identity
            return
        }
        mountedRead = .init(selection: selected, identity: identity,
                            request: .init(holder: historyOwner, selection: visualSelection,
                                           source: source, bridge: bridge, language: language))
    }

    /// - Input: captured local visit and native presentation receipt.
    /// - Output: whether the bounded read still owns this ordinary scene center.
    /// - What: rejects stale chat/project, DB generation, hide/reopen, and remount.
    /// - Dependencies: exact scene selection and browser request ownership.
    private func isCurrent(_ captured: MountedRead) -> Bool {
        mountedRead?.request.id == captured.request.id
            && readIdentity == captured.identity
            && selectionOwner.isCurrent(captured.selection, sceneID: sceneID, bridge: bridge)
            && captured.request.selectionIsCurrent()
    }

    /// - Input: no still-mounted previous read.
    /// - Output: only this scene's previous browser request released.
    /// - What: an older disappearing surface cannot clear another exact request.
    /// - Dependencies: PassiveVisualHistoryRequest.leave.
    private func releaseRead() {
        mountedRead?.request.leave()
        mountedRead = nil
    }
}
