import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: live ordinary chat selection, mounted scene and owning bridge.
    /// - Output: whether to show the explicit saved-history preview control.
    /// - What: only a stable local passive tail may read the scene's history
    ///   source; this check never opens it or requests a byte of history.
    /// - Dependencies: exact scene holder, MessageStore ownership and flags.
    private var canOpenPassiveVisualHistory: Bool {
        guard let scene = passiveScrollSceneID,
              let holder = workspacePassiveVisualHistory,
              holder.source(sceneID: scene, bridge: appState.databaseBridge) != nil,
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              bridge.db.startupReadReceipt != nil,
              let chat = messageStore.currentSessionID, !chat.isEmpty,
              let selected = appState.selectedSession,
              selected.id.utf8.elementsEqual(chat.utf8), !selected.directory.isEmpty,
              let workspace = appState.selectedWorkspace, !workspace.path.isEmpty,
              messageStore.hasCompletedPassiveLocalHistory(sessionID: chat,
                                                           visitID: messageStore.partsHydrationVisitID),
              messageStore.visibleWindowStart != nil, messageStore.hasMoreMessages, !messageStore.hasNewerMessages,
              !messageStore.isLoadingMessages, !messageStore.isLoadingOlder, !messageStore.isPagingOlder,
              !messageStore.hasUnsavedHistoryChanges, !visibleSessionIsStreaming, !appState.serverConnected,
              messageStore.passiveStructuralProtectedHistoryIDs(sessionID: chat,
                  visitID: messageStore.partsHydrationVisitID) != nil else {
            return false
        }
        return true
    }

    /// - Input: the current ordinary feed's scroll reader.
    /// - Output: the same viewport with an optional compact history control.
    /// - What: only an overlay in the existing 16pt message-row gutter;
    ///   availability changes must never resize or reposition the feed.
    /// - Dependencies: canOpenPassiveVisualHistory, explicit opening.
    package func passiveVisualHistoryEntry<Content: View>(_ content: Content) -> some View {
        content.modifier(PassiveVisualHistoryEntryOverlay(
            isAvailable: canOpenPassiveVisualHistory, language: appState.appLanguage,
            onOpen: openPassiveVisualHistory))
    }

    /// - Input: explicit user click on the available local history control.
    /// - Output: a sheet request with one exact scene, chat, visit and DB generation.
    /// - What: establishes local passive authority; no automatic page read,
    ///   canonical message mutation or provider/tool interaction.
    /// - Dependencies: scene holder, source and current stored selection.
    private func openPassiveVisualHistory() {
        guard canOpenPassiveVisualHistory,
              let holder = workspacePassiveVisualHistory, let scene = passiveScrollSceneID,
              let chat = messageStore.currentSessionID, let selected = appState.selectedSession,
              let workspace = appState.selectedWorkspace, selected.id.utf8.elementsEqual(chat.utf8),
              let source = holder.source(sceneID: scene, bridge: appState.databaseBridge) else { return }
        let visit = messageStore.partsHydrationVisitID
        let scope = PassiveVisualHistoryScope(
            owner: .init(windowID: scene, chatID: chat, displayGeneration: UUID()),
            projectRoot: workspace.path, sessionDirectory: selected.directory,
            hydrationVisitID: visit, sourceRevision: passiveStructuralRuntime.sourceRevision)
        let bridge = appState.databaseBridge
        guard let selection = holder.select(scope: scope, sceneID: scene, bridge: bridge) else { return }
        passiveVisualHistoryRequest = .init(holder: holder, selection: selection, source: source,
                                            bridge: bridge, language: appState.appLanguage)
    }

    /// - Input: immutable saved-history sheet request.
    /// - Output: current actual panel compatibility, independent of remembered row IDs.
    /// - What: checks every current owner dimension before a visual read publishes.
    /// - Dependencies: scene selection, current MessageStore bridge/visit and AppState.
    private func passiveVisualHistoryIsCurrent(_ request: PassiveVisualHistoryRequest) -> Bool {
        let scope = request.scope
        guard canOpenPassiveVisualHistory, workspacePassiveVisualHistory === request.holder,
              passiveScrollSceneID == scope.owner.windowID, appState.databaseBridge === request.bridge,
              let selected = appState.selectedSession,
              selected.id.utf8.elementsEqual(scope.owner.chatID.utf8),
              selected.directory.utf8.elementsEqual(scope.sessionDirectory.utf8),
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.selectedWorkspace?.path.utf8.elementsEqual(scope.projectRoot.utf8) == true,
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              passiveStructuralRuntime.sourceRevision == scope.sourceRevision else { return false }
        return request.selectionIsCurrent()
    }

    /// - Input: existing ordinary chat column.
    /// - Output: unchanged canonical column with an explicit read-only sheet.
    /// - What: no default duplicate feed or automatic read; opening uses a
    ///   separate scroll view and leaves the ordinary actions and viewport intact.
    /// - Dependencies: scene request, passive browser and current panel owner.
    package func passiveVisualHistoryHost<Content: View>(_ content: Content) -> some View {
        let current = passiveVisualHistoryRequest.map { passiveVisualHistoryIsCurrent($0) } ?? false
        return content
            .sheet(item: $passiveVisualHistoryRequest) { request in
                PassiveVisualHistoryBrowser(request: request) {
                    passiveVisualHistoryRequest?.id == request.id && passiveVisualHistoryIsCurrent(request)
                }
            }
            .onReceive(messageStore.objectWillChange) { _ in
                closePassiveVisualHistory()
            }
            .onChange(of: current) { _, valid in
                if !valid { closePassiveVisualHistory() }
            }
            .onDisappear { closePassiveVisualHistory() }
    }

    /// - Input: any canonical publisher/selection invalidation or panel disappearance.
    /// - Output: closed read-only sheet and no retained visual selection.
    /// - What: does not change ordinary chat selection, scrolling, or stored messages.
    /// - Dependencies: exact captured request.
    private func closePassiveVisualHistory() {
        guard let request = passiveVisualHistoryRequest else { return }
        request.leave()
        passiveVisualHistoryRequest = nil
    }
}
