import AppKit
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import Observation
import SwiftUI

/// The chat retains its own raw tail. This object owns only the display rows
/// fetched for an older viewport in one native mount.
@MainActor
@Observable
final class OrdinaryInlineHistory {
    let state = PassiveInlineHistoryState()
    let transaction = PassiveInlineHistoryAnchorTransaction()
    let earlierCache = PassiveInlineEarlierCacheRuntime()
    private(set) var rows: [Message] = []
    @ObservationIgnored private(set) var request: PassiveInlineHistoryRequest?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var pendingID: UUID?
    @ObservationIgnored private weak var scrollBridge: ChatScrollBridge?
    @ObservationIgnored private var workspaceHandle: PassiveChatScrollHandle?
    @ObservationIgnored private var earlierCacheBinding: PassiveInlineEarlierCacheRuntime.Binding?

    /// - Input: Scene and original workspace bridge.
    /// - Output: Stable handle used by both the native ledger and visible history.
    /// - What: Do not reset a pending anchor when SwiftUI reevaluates the same document.
    /// - Dependencies: Exact attachment receipt at reservation time.
    func handle(scene: UUID, bridge: ChatScrollBridge) -> PassiveChatScrollHandle? {
        if scrollBridge !== bridge || workspaceHandle?.sceneID != scene {
            scrollBridge = bridge
            workspaceHandle = .mountedWorkspace(ownerID: scene, bridge: bridge)
        }
        return workspaceHandle
    }

    /// - Input: Optional stamp of the departing mount.
    /// - Output: No outstanding visual read or retained prefix for that mount.
    /// - What: Prevent a late cancellation from disposing another visit.
    /// - Dependencies: Existing one-shot page and native reservation.
    func leave(stamp: PassiveLazyPrependStamp? = nil) {
        guard stamp == nil || request?.capture.nativeStamp == stamp else { return }
        pending?.cancel()
        pending = nil
        pendingID = nil
        retirePresentation()
    }

    /// - Input: This display owner's old page/read state.
    /// - Output: An empty, unauthorized passive presentation.
    /// - What: Retire the old proof without cancelling its caller's current navigation token.
    /// - Dependencies: One-shot native transaction and bound source state.
    private func retirePresentation() {
        earlierCache.resetVisit()
        earlierCacheBinding = nil
        transaction.leave(pageID: transaction.publishedPage?.id, reservationID: transaction.currentReservationID)
        state.cancel()
        request = nil
        rows = []
    }

    /// - Input: A stable scene, raw suffix and loaded session.
    /// - Output: Count and cursor only, never earlier message payload.
    /// - What: Open concurrently with navigator readiness and native rendering.
    /// - Dependencies: PassiveInlineHistoryState.
    func prepare(_ next: PassiveInlineHistoryRequest, backend: PassiveInlineEarlierCacheRuntime.Backend? = nil,
                 isCurrent: @MainActor () -> Bool) async {
        guard isCurrent(), !Task.isCancelled else { return }
        let recovering = request?.capture.nativeStamp == next.capture.nativeStamp
            && (state.phase == .unavailable || transaction.publishedPage?.contentAuthorized == false)
        let frozenBackend = recovering ? earlierCacheBinding?.backend : backend
        if request?.capture.nativeStamp != next.capture.nativeStamp || state.phase == .unavailable {
            leave()
        }
        if let binding = earlierCacheBinding,
           !binding.matches(next, backend: binding.backend, stateVisit: state.cacheOwnershipVisitID) {
            earlierCache.resetVisit()
            earlierCacheBinding = nil
        }
        let fresh = request == nil || (recovering && frozenBackend != nil)
        await prepareCurrent(next, newBindingBackend: fresh ? frozenBackend : nil, isCurrent: isCurrent)
    }

    /// - Input: Exact caller-admitted metadata request and optional frozen cache owner.
    /// - Output: Current read state and its newly prepared derivative-cache binding, if admitted.
    /// - What: Does not cancel the calling navigation token or adopt a replacement backend.
    /// - Dependencies: Exact current request, source/bridge and state visit identity.
    private func prepareCurrent(_ next: PassiveInlineHistoryRequest,
                                newBindingBackend: PassiveInlineEarlierCacheRuntime.Backend?,
                                isCurrent: @MainActor () -> Bool) async {
        guard isCurrent(), !Task.isCancelled else { return }
        request = next
        await state.prepare(next, isCurrent: isCurrent)
        let preparedVisit = state.cacheOwnershipVisitID
        if earlierCacheBinding == nil, let backend = newBindingBackend, let current = request,
           current.holder === next.holder, current.capture.source === next.capture.source,
           current.capture.bridge === next.capture.bridge, current.capture.scope == next.capture.scope,
           current.capture.nativeStamp == next.capture.nativeStamp, current.capture.rawKeys == next.capture.rawKeys,
           (state.phase == .ready || state.phase == .complete), isCurrent(), !Task.isCancelled,
           state.cacheOwnershipVisitID == preparedVisit, request?.capture.nativeStamp == next.capture.nativeStamp,
           request?.capture.source === next.capture.source {
            earlierCacheBinding = .init(request: next, backend: backend, stateVisit: preparedVisit)
        }
        #if DEBUG
        trace("open")
        #endif
    }

    /// - Input: A user input on the current scroll, including another wheel gesture.
    /// - Output: Old pending read or correction revoked, already mounted page retained.
    /// - What: Never let a late insertion move a reader who has moved on.
    /// - Dependencies: PassiveInlineHistoryAnchorTransaction.
    func interrupt() {
        earlierCache.noteInput()
        pending?.cancel()
        pending = nil
        pendingID = nil
        if let id = transaction.currentReservationID { transaction.noteInteraction(reservationID: id) }
    }

    /// - Input: A genuine navigation edge, current mount and a live owner predicate.
    /// - Output: One bounded read on a settled viewport, with no mutation of the source feed.
    /// - What: Coalesce wheel packets, then reserve the actual visible marker before accessing payload.
    /// - Dependencies: ChatWindowLogic, native ledger and one-shot read permit.
    func requestPage(runtime: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger,
                     bridge: ChatScrollBridge, isCurrent: @escaping @MainActor () -> Bool) {
        guard let request, !transaction.hasPendingPresentation else { return }
        earlierCache.noteInput()
        pending?.cancel()
        let token = UUID()
        pendingID = token
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
            guard let self, self.pendingID == token else { return }
            defer {
                if self.pendingID == token {
                    self.pendingID = nil
                    self.pending = nil
                }
            }
            guard isCurrent(), !Task.isCancelled, self.pendingID == token, let handle = self.handle(
                scene: request.capture.scope.owner.windowID, bridge: bridge),
                  let attachment = handle.attachmentReceipt() else { return }
            guard Self.isNearTop(handle) else { return }
            if self.state.phase == .unavailable || self.transaction.publishedPage?.contentAuthorized == false {
                // This genuine request is already the retry. Calling leave()
                // here would cancel its own task and discard its replacement.
                // Old content is no longer authorized; do not retract a
                // prefix under a reader who has no actual canonical row yet.
                // A fresh same-owner canonical marker is the only safe origin.
                guard let anchor = runtime.registry.visibleAnchor(stamp: request.capture.nativeStamp, ledger: ledger),
                      !anchor.isAtPhysicalBottom,
                      request.capture.rawKeys.contains(where: { $0.id.utf8.elementsEqual(anchor.rowID.utf8) }),
                      handle.acceptsCurrent(attachment, expectedMapping: anchor.mapping) else { return }
                let frozenBackend = self.earlierCacheBinding?.backend
                self.retirePresentation()
                await self.prepareCurrent(request, newBindingBackend: frozenBackend, isCurrent: {
                    guard self.pendingID == token, !Task.isCancelled, handle.acceptsCurrent(attachment),
                          isCurrent() else { return false }
                    return self.pendingID == token && !Task.isCancelled && handle.acceptsCurrent(attachment)
                })
            }
            guard !Task.isCancelled, isCurrent(), self.pendingID == token, !Task.isCancelled,
                  handle.acceptsCurrent(attachment), Self.isNearTop(handle) else { return }
            await self.read(request, runtime: runtime, ledger: ledger, handle: handle, isCurrent: isCurrent)
        }
    }

    /// - Input: The same mounted reader's actual current native geometry.
    /// - Output: A settled viewport still within the ordinary prefetch distance.
    /// - What: Recheck after any recovery read; no stale geometry authorizes more paging.
    /// - Dependencies: Current scene-local scroll snapshot.
    private static func isNearTop(_ handle: PassiveChatScrollHandle) -> Bool {
        let sample = handle.currentSnapshot()
        return !handle.isLiveScrolling && sample.viewportHeight > 0
            && sample.offsetY < sample.viewportHeight * ChatWindowLogic.prefetchScreens
    }

    /// - Input: Current scope, native scroll, and exact visibility lease.
    /// - Output: Oldest adjacent page prepended atomically with its native correction request.
    /// - What: Stage bounded keys, then decode normal lite messages and their tool receipts only on demand.
    /// - Dependencies: DatabaseBridge.inlineHistoryMessages and the existing native transaction.
    private func read(_ request: PassiveInlineHistoryRequest, runtime: PassiveLazyPrependRuntime,
                      ledger: PassiveChatRemountLedger, handle: PassiveChatScrollHandle,
                      isCurrent: @MainActor () -> Bool) async {
        let reservation: PassiveInlineHistoryAnchorTransaction.Reservation
        if let page = transaction.publishedPage {
            guard rows.count < request.capture.windowStart,
                  let next = transaction.reserveContinuation(pageID: page.id, state: state, request: request,
                    runtime: runtime, ledger: ledger, scrollHandle: handle, includingEarlier: true, isCurrent: isCurrent)
            else { return }
            reservation = next
            await state.readContinuation(next.permit, request: request, isCurrent: isCurrent)
        } else {
            guard let next = transaction.reserve(state: state, request: request, runtime: runtime,
                    ledger: ledger, scrollHandle: handle, isCurrent: isCurrent) else { return }
            reservation = next
            await state.readAdjacent(next.permit, request: request, isCurrent: isCurrent)
        }
        guard let interval = state.stagedInterval, !Task.isCancelled, isCurrent(),
              transaction.currentReservationID == reservation.id else {
            transaction.noteInteraction(reservationID: reservation.id)
            return
        }
        let receipts = state.stagedRows.map(\.receipt), bridge = request.capture.bridge
        let decode = Task.detached(priority: .userInitiated) { () -> [Message]? in
            guard !Task.isCancelled else { return nil }
            do { return try bridge.inlineHistoryMessages(interval: interval, receipts: receipts) }
            catch { return nil }
        }
        let result = await withTaskCancellationHandler { await decode.value } onCancel: { decode.cancel() }
        guard let result, !Task.isCancelled, isCurrent(), transaction.currentReservationID == reservation.id,
              result.count == receipts.count, result.count == state.stagedRows.count,
              zip(result, state.stagedRows).allSatisfy({ $0.id.utf8.elementsEqual($1.messageID.utf8) && $0.role == $1.role }),
              transaction.publish(reservation, state: state, request: request, isCurrent: isCurrent) else {
            transaction.noteInteraction(reservationID: reservation.id)
            return
        }
        rows.insert(contentsOf: result, at: 0)
        #if DEBUG
        trace("insert")
        #endif
    }

    /// - Input: Same exact native stamp and visible session as the currently staged tail.
    /// - Output: Published page with no stale or foreign rows.
    /// - What: Keep a single source of authority while retaining native identities between adjacent pages.
    /// - Dependencies: Current epoch, source, visit and raw keys.
    func page(stamp: PassiveLazyPrependStamp?) -> PassiveInlineHistoryPresentation? {
        guard !rows.isEmpty, let request, let stamp, request.capture.nativeStamp == stamp,
              let page = transaction.page(scope: request.capture.scope, nativeStamp: stamp),
              page.contentAuthorized, page.geometryRowCount == rows.count else { return nil }
        return page
    }

    /// - Input: A scoped row action and the owning panel's modification and visit checks.
    /// - Output: Whether the normal handler can proceed against its message store.
    /// - What: Only a permitted, explicit prefix action may seek the exact row into raw history.
    /// - Dependencies: Current display page, panel ownership and MessageStore.
    func admitAction(_ id: String, store: MessageStore, canModify: @MainActor (String) -> Bool,
                     isCurrent: @MainActor (PassiveOrdinaryLatestTenNavigation.Capture) -> Bool) -> Bool {
        guard !rows.isEmpty, let capture = request?.capture,
              rows.contains(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return true }
        earlierCache.noteInput()
        let chat = capture.scope.owner.chatID
        guard page(stamp: capture.nativeStamp) != nil, canModify(chat), isCurrent(capture) else { return false }
        return store.loadOlderUntilContains(sessionId: chat, messageID: id)
            && store.messages.contains(where: { $0.id.utf8.elementsEqual(id.utf8) })
    }

    /// - Input: exact actual ordinary body, owner and current local native reader.
    /// - Output: a passive detached-cache observation context, never a body publisher.
    /// - What: no outstanding read/correction; retain every decoded display row.
    /// - Dependencies: exact canonical keys, source epoch, A01 owner and native lease.
    func earlierCacheContext(publication: PassiveLazyPrependRuntime.Publication?, runtime: PassiveLazyPrependRuntime,
                             ledger: PassiveChatRemountLedger, bridge: ChatScrollBridge,
                             backend: PassiveInlineEarlierCacheRuntime.Backend,
                             isCurrent: @escaping @MainActor () -> Bool) -> PassiveInlineEarlierCacheRuntime.Context? {
        guard let publication, let request, earlierCacheBinding?.matches(request, backend: backend, stateVisit: state.cacheOwnershipVisitID) == true,
              pending == nil, !transaction.hasPendingPresentation,
              request.capture.nativeStamp == publication.stamp,
              PassiveLazyPrependRuntime.exact(publication.rawIDs, request.capture.rawKeys.map(\.id)),
              let handle = handle(scene: request.capture.scope.owner.windowID, bridge: bridge),
              isCurrent() else { return nil }
        return .init(publication: publication, runtime: runtime, ledger: ledger, handle: handle,
                     preview: transaction.previewRegistry, backend: backend, isCurrent: { [weak self] in
            guard let self, let current = self.request, self.earlierCacheBinding?.matches(current, backend: backend, stateVisit: self.state.cacheOwnershipVisitID) == true,
                  self.pending == nil, !self.transaction.hasPendingPresentation,
                  current.capture.nativeStamp == request.capture.nativeStamp,
                  current.capture.scope == request.capture.scope,
                  current.capture.source === request.capture.source,
                  self.transaction.publishedPage?.contentAuthorized == true else { return false }
            return isCurrent()
        })
    }

    /// - Input: A live page's session and ownership check.
    /// - Output: Standard row callbacks for the display-only prefix.
    /// - What: Hydrate selected heavy parts and individual tool results without registering an active turn.
    /// - Dependencies: DatabaseBridge and exact stored part receipts.
    func hydration(for page: PassiveInlineHistoryPresentation,
                   isCurrent: @escaping @MainActor () -> Bool) -> MessagePartsHydrationAction? {
        guard let capture = request?.capture else { return nil }
        let bridge = capture.bridge, chat = page.scope.owner.chatID, visit = page.scope.hydrationVisitID
        let stamp = page.nativeStamp
        return .init(store: ObjectIdentifier(self), bridge: ObjectIdentifier(bridge), sessionID: chat, visitID: visit,
            run: { [weak self] id in
                guard let self, isCurrent(), self.page(stamp: stamp) != nil,
                      let index = self.rows.firstIndex(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return }
                let source = self.rows[index]
                guard !source.isStreaming, source.role != .assistant || source.isFinished,
                      let stored = bridge.loadOwnedHeavyParts(for: source, sessionID: chat),
                      let filled = DatabaseBridge.fillHeavyPartPlaceholders(current: source.parts, stored: stored),
                      isCurrent(), self.page(stamp: stamp) != nil else { return }
                self.rows[index].parts = filled
            }, readToolResult: { [weak self] id, receipt in
                guard let self, isCurrent(), self.page(stamp: stamp) != nil,
                      let row = self.rows.first(where: { $0.id.utf8.elementsEqual(id.utf8) }),
                      row.liteToolResultSnapshotID == receipt.snapshotID,
                      ToolResultReadLogic.eligibleParts(in: row)[receipt.part.callID] == receipt.part else { return nil }
                let part = receipt.part
                do {
                    let result = try bridge.db.getOwnedToolResult(partID: part.recordID, callID: part.callID,
                        toolName: part.toolName, messageID: id, sessionID: chat)
                    return isCurrent() && self.page(stamp: stamp) != nil ? result : nil
                } catch { return nil }
            })
    }

    #if DEBUG
    /// - Input: Current fixture stage.
    /// - Output: Opt-in local counts, no chat text or paths.
    /// - What: Distinguish logical availability from decoded and canonical rows.
    /// - Dependencies: Debug environment.
    func trace(_ event: String) {
        guard ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1" else { return }
        let raw = request?.capture.rawKeys.count ?? 0
        let logical = state.intervalRowCount ?? -1
        let text = "P01 \(event) raw=\(raw) logical=\(logical) decoded=\(rows.count) phase=\(state.phase) anchor=\(transaction.outcome)\n"
        FileHandle.standardError.write(Data(text.utf8))
    }
    #endif
}
