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
/// The source owns page and byte bounds. Retain the current immutable page
/// and at most one explicitly recovered row, never canonical/model state.
@MainActor
@Observable
package final class PassiveVisualHistoryBrowserState {
    package enum Phase: Equatable {
        case loading
        case ready
        case empty
        case unavailable
    }

    /// One actual open request, including the exact holder, source and bridge
    /// objects. A matching chat or request UUID alone is not authority.
    fileprivate struct RequestIdentity: Equatable, Sendable {
        let selection: WorkspacePassiveVisualHistoryPresentation.Selection
        let holder: ObjectIdentifier
        let source: ObjectIdentifier
        let bridge: ObjectIdentifier

        /// - Input: one immutable saved-history request.
        /// - Output: exact selection and object identities, without reading data.
        /// - What: distinguishes different source objects even for the same scope.
        /// - Dependencies: ObjectIdentifier and the explicit request.
        init(_ request: PassiveVisualHistoryRequest) {
            selection = request.selection
            holder = ObjectIdentifier(request.holder)
            source = ObjectIdentifier(request.source)
            bridge = ObjectIdentifier(request.bridge)
        }
    }

    /// A Retry belongs to this particular unavailable read, not to a later
    /// unavailable page with matching chat/selection identifiers.
    package struct RetryPermit: Equatable, Sendable {
        fileprivate let readID: UUID
        fileprivate let request: RequestIdentity
    }

    package private(set) var phase: Phase = .loading
    package private(set) var opening: PassiveVisualHistorySource.Opening?
    package private(set) var page: PassiveVisualHistoryPage?
    package private(set) var pageID = UUID()
    package private(set) var isPaging = false
    package private(set) var materializedRow: PassiveVisualHistoryRow?
    package private(set) var materializingReceipt: PassiveVisualHistoryRowReceipt?
    package private(set) var failedMaterializationReceipt: PassiveVisualHistoryRowReceipt?
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var openRequest: RequestIdentity?

    package init() {}

    /// The selected page remains immutable; at most one explicitly recovered
    /// row replaces its exact display slot. No page cursor or row ID changes.
    package var displayRows: [PassiveVisualHistoryRow] {
        guard let page else { return [] }
        guard let materializedRow else { return page.rows }
        return page.rows.map { $0.receipt == materializedRow.receipt ? materializedRow : $0 }
    }

    /// - Input: the explicit scene request and a live panel ownership check.
    /// - Output: newest bounded page or a read-only unavailable state.
    /// - What: detached read-only opening and tail page; both results require
    ///   the same live selection, request receipt and actual panel owner.
    /// - Dependencies: passive source, current scene selection, accept.
    package func open(_ request: PassiveVisualHistoryRequest, isCurrent: @MainActor () -> Bool) async {
        cancel()
        let id = readID
        openRequest = RequestIdentity(request)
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

    /// - Input: the same mounted request that became unavailable and its live owner check.
    /// - Output: a one-use explicit Retry permit, never a new selection or source.
    /// - What: a foreign request or healthy/loading page cannot obtain a Retry.
    /// - Dependencies: exact request identity, unavailable read ID and current selection.
    package func retryPermit(_ request: PassiveVisualHistoryRequest,
                             isCurrent: @MainActor () -> Bool) -> RetryPermit? {
        let identity = RequestIdentity(request)
        guard phase == .unavailable, openRequest == identity,
              isRetrySourceCurrent(request), isCurrent() else { return nil }
        return .init(readID: readID, request: identity)
    }

    /// - Input: the exact unavailable read's captured button and still-current mounted request.
    /// - Output: a fresh bounded read of the same saved history, or no change if stale.
    /// - What: consumes the permit synchronously before awaiting the existing open;
    ///   no previous page, old write stamp, active feed or foreign source is restored.
    /// - Dependencies: current request/selection, exact read ID and open.
    package func retry(_ permit: RetryPermit, request: PassiveVisualHistoryRequest,
                       isCurrent: @MainActor () -> Bool) async {
        guard !Task.isCancelled, phase == .unavailable, readID == permit.readID,
              openRequest == permit.request, permit.request == RequestIdentity(request),
              isRetrySourceCurrent(request), isCurrent() else { return }
        readID = UUID()
        phase = .loading
        await open(request, isCurrent: isCurrent)
    }

    /// - Input: request supplied by the mounted unavailable browser.
    /// - Output: current exact bound source and selection, never a replacement object.
    /// - What: even a same-chat source with a different identity is not a Retry source.
    /// - Dependencies: scene history holder, exact request bridge and current selection.
    private func isRetrySourceCurrent(_ request: PassiveVisualHistoryRequest) -> Bool {
        request.selectionIsCurrent()
            && request.holder.source(sceneID: request.scope.owner.windowID, bridge: request.bridge) === request.source
    }

    /// - Input: explicit previous/next action with the rendered page ID and current exact ownership.
    /// - Output: replacement bounded page only when that page's exact cursor succeeds.
    /// - What: a delayed control cannot navigate a successor or a remount of the same rows.
    ///   The current page stays visible until the new read resolves.
    /// - Dependencies: rendered page identity, opaque cursor, passive source and live scope.
    package func navigate(older: Bool, presentedPageID: UUID, request: PassiveVisualHistoryRequest,
                          isCurrent: @MainActor () -> Bool) async {
        guard !Task.isCancelled, pageID == presentedPageID, openRequest == RequestIdentity(request),
              phase == .ready, !isPaging, materializingReceipt == nil, let opening, let page,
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
        clearMaterialization()
        pageID = UUID()
        isPaging = false
    }

    /// - Input: rendered page ID and an opaque receipt for one budget-omitted row.
    /// - Output: at most one individually bounded, exact saved-text replacement.
    /// - What: the same stored row in a remounted page does not authorize an old control;
    ///   this remains a saved-text read, not ordinary hydration, scroll or action dispatch.
    /// - Dependencies: current page, exact source and write-stamp authority.
    package func materialize(_ receipt: PassiveVisualHistoryRowReceipt, presentedPageID: UUID,
                             request: PassiveVisualHistoryRequest, isCurrent: @MainActor () -> Bool) async {
        guard !Task.isCancelled, pageID == presentedPageID, openRequest == RequestIdentity(request),
              phase == .ready, !isPaging, materializingReceipt == nil, let opening, let page,
              materializedRow?.receipt != receipt,
              let expected = page.rows.first(where: { $0.receipt == receipt && $0.canReadVisibleTextIndividually })
        else { return }
        guard request.selectionIsCurrent(), isCurrent() else {
            invalidate()
            return
        }
        let id = UUID()
        readID = id
        materializingReceipt = receipt
        failedMaterializationReceipt = nil
        let source = request.source
        let scope = request.scope
        let read = Task.detached(priority: .utility) {
            try? source.readRow(opening: opening, currentScope: scope, receipt: receipt) // best-effort: failed read only leaves a saved-text placeholder
        }
        let recovered = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard accepts(request, id: id, isCurrent: isCurrent), readID == id else { return }
        guard pageID == presentedPageID, materializingReceipt == receipt,
              (try? source.isCurrent(opening: opening, currentScope: scope)) == true, // best-effort: failed stamp denies any recovered row
              request.selectionIsCurrent() else {
            invalidate()
            return
        }
        materializingReceipt = nil
        guard let recovered, recovered.receipt == receipt, recovered.index == expected.index,
              recovered.messageID.utf8.elementsEqual(expected.messageID.utf8),
              !recovered.canReadVisibleTextIndividually else {
            failedMaterializationReceipt = receipt
            return
        }
        materializedRow = recovered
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
        openRequest = nil
        page = nil
        opening = nil
        isPaging = false
        clearMaterialization()
        phase = .loading
    }

    /// - Input: no materialized row for the next page or visit.
    /// - Output: no retained independent payload or pending row control.
    /// - What: page changes never accumulate extra row bodies.
    /// - Dependencies: one active materialization slot.
    private func clearMaterialization() {
        materializedRow = nil
        materializingReceipt = nil
        failedMaterializationReceipt = nil
    }

    /// - Input: none. - Output: unavailable visual surface with no stale payload.
    /// - What: invalidates local read authority, never touching canonical data.
    /// - Dependencies: cancel.
    private func invalidate() {
        let request = openRequest
        cancel()
        // Only the exact originating request may explicitly retry this failure.
        // A real cancel/disappearance still drops the request altogether.
        openRequest = request
        phase = .unavailable
    }
}
