import Foundation
import Observation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Created only by an explicit saved-history opening in the mounted scene.
package struct PassiveVisualHistoryRequest: Identifiable {
    package let holder: WorkspacePassiveVisualHistoryPresentation
    package let selection: WorkspacePassiveVisualHistoryPresentation.Selection
    package let source: PassiveVisualHistorySource
    package let bridge: DatabaseBridge
    package let language: AppLanguage

    package init(holder: WorkspacePassiveVisualHistoryPresentation,
                 selection: WorkspacePassiveVisualHistoryPresentation.Selection,
                 source: PassiveVisualHistorySource, bridge: DatabaseBridge, language: AppLanguage) {
        self.holder = holder
        self.selection = selection
        self.source = source
        self.bridge = bridge
        self.language = language
    }

    package var id: UUID { selection.selectionID }
    package var scope: PassiveVisualHistoryScope { selection.scope }

    /// - Input: the exact current scene generation, independent of a panel's live state.
    /// - Output: whether the selected source still authorizes this request.
    /// - What: never grants authority from a bare chat ID or a global database.
    /// - Dependencies: scene holder, immutable selection, bridge.
    @MainActor
    package func selectionIsCurrent() -> Bool {
        holder.isCurrent(selection, sceneID: scope.owner.windowID, bridge: bridge)
    }

    /// - Input: the exact sheet being dismissed.
    /// - Output: no retained selection for its current scene, not a newer sheet's selection.
    /// - What: cancels only this request's passive read authority.
    /// - Dependencies: current scene selection.
    @MainActor
    package func leave() {
        guard selectionIsCurrent() else { return }
        holder.clearSelection(sceneID: scope.owner.windowID, bridge: bridge)
    }
}

/// A single explicitly viewed page, not a parallel active MessageStore.
/// The source itself owns page and byte bounds. We retain only its current
/// immutable page; no history row is copied into canonical/model state.
@MainActor
@Observable
package final class PassiveVisualHistoryBrowserState {
    package enum Phase: Equatable {
        case loading
        case ready
        case empty
        case unavailable
    }

    package private(set) var phase: Phase = .loading
    package private(set) var opening: PassiveVisualHistorySource.Opening?
    package private(set) var page: PassiveVisualHistoryPage?
    package private(set) var pageID = UUID()
    package private(set) var isPaging = false
    @ObservationIgnored private var readID = UUID()

    package init() {}

    /// - Input: the explicit scene request and a live panel ownership check.
    /// - Output: newest bounded page or a read-only unavailable state.
    /// - What: detached read-only opening and tail page; both results require
    ///   the same live selection, request receipt and actual panel owner.
    /// - Dependencies: passive source, current scene selection, accept.
    package func open(_ request: PassiveVisualHistoryRequest, isCurrent: @MainActor () -> Bool) async {
        cancel()
        let id = readID
        guard request.selectionIsCurrent(), isCurrent() else {
            phase = .unavailable
            return
        }
        let source = request.source
        let scope = request.scope
        let read = Task.detached(priority: .utility) {
            try? source.open(scope: scope) // best-effort: unavailable preview, no canonical fallback
        }
        let opened = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard accepts(request, id: id, isCurrent: isCurrent) else { return }
        guard let opened, opened.scope == scope,
              opened.interval.generation == request.selection.databaseGeneration else {
            phase = .unavailable
            return
        }
        guard opened.interval.rowCount > 0 else {
            guard (try? source.isCurrent(opening: opened, currentScope: scope)) == true else { // best-effort: failed stamp denies empty preview
                invalidate()
                return
            }
            phase = .empty
            return
        }
        let readPage = Task.detached(priority: .utility) {
            try? source.readPage(opening: opened, currentScope: scope, direction: .older, cursor: nil, rowLimit: 60) // best-effort: failed read disables preview
        }
        let firstPage = await withTaskCancellationHandler { await readPage.value } onCancel: { readPage.cancel() }
        guard accepts(request, id: id, isCurrent: isCurrent) else { return }
        guard let firstPage, !firstPage.rows.isEmpty,
              (try? source.isCurrent(opening: opened, currentScope: scope)) == true else { // best-effort: failed stamp denies stale page
            invalidate()
            return
        }
        opening = opened
        page = firstPage
        pageID = UUID()
        phase = .ready
    }

    /// - Input: explicit previous/next page action and current exact ownership.
    /// - Output: replacement bounded page only when its exact cursor succeeds.
    /// - What: never accumulates pages or seeks/modifies canonical history;
    ///   the previous visual page stays available until the new read resolves.
    /// - Dependencies: opaque page cursor, passive source and live scope.
    package func navigate(older: Bool, request: PassiveVisualHistoryRequest,
                          isCurrent: @MainActor () -> Bool) async {
        guard phase == .ready, !isPaging, let opening, let page,
              let cursor = older ? page.olderCursor : page.newerCursor else { return }
        guard request.selectionIsCurrent(), isCurrent() else {
            invalidate()
            return
        }
        let id = UUID()
        readID = id
        isPaging = true
        let source = request.source
        let scope = request.scope
        let read = Task.detached(priority: .utility) {
            try? source.readPage(opening: opening, currentScope: scope, // best-effort: local preview only, no active history fallback
                                 direction: older ? .older : .newer, cursor: cursor, rowLimit: 60)
        }
        let next = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard accepts(request, id: id, isCurrent: isCurrent) else { return }
        guard let next, !next.rows.isEmpty,
              (try? source.isCurrent(opening: opening, currentScope: scope)) == true else { // best-effort: failed stamp denies replacement page
            invalidate()
            return
        }
        self.page = next
        pageID = UUID()
        isPaging = false
    }

    /// - Input: request, read identifier and current panel validation.
    /// - Output: true only when the completed read may mutate this exact visual page.
    /// - What: rejects old tasks, canceled visits, changed owner/bridge and stale A→B→A.
    /// - Dependencies: scene selection, Task cancellation.
    private func accepts(_ request: PassiveVisualHistoryRequest, id: UUID,
                         isCurrent: @MainActor () -> Bool) -> Bool {
        guard readID == id else { return false }
        guard !Task.isCancelled, request.selectionIsCurrent(), isCurrent() else {
            invalidate()
            return false
        }
        return true
    }

    /// - Input: none. - Output: no retained page and no deliverable outstanding read.
    /// - What: source reads already in flight can finish but may not publish.
    /// - Dependencies: one-shot read identifier.
    package func cancel() {
        readID = UUID()
        page = nil
        opening = nil
        isPaging = false
        phase = .loading
    }

    /// - Input: none. - Output: unavailable visual surface with no stale payload.
    /// - What: invalidates local read authority, never touching canonical data.
    /// - Dependencies: cancel.
    private func invalidate() {
        cancel()
        phase = .unavailable
    }
}
