import Foundation
import Observation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// A read-only inline preparation uses the ordinary scene's existing bound
/// source. It does not select a saved-history browser, open a second bridge,
/// construct a Message, or gain the authority to change the ordinary feed.
@MainActor
package struct PassiveInlineHistoryRequest {
    package let holder: WorkspacePassiveVisualHistoryPresentation
    package let capture: PassiveOrdinaryLatestTenNavigation.Capture
    package let includePreviewText: Bool

    package init(holder: WorkspacePassiveVisualHistoryPresentation,
                 capture: PassiveOrdinaryLatestTenNavigation.Capture, includePreviewText: Bool = true) {
        self.holder = holder
        self.capture = capture
        self.includePreviewText = includePreviewText
    }

    /// - Input: the supplied immutable ordinary local tail and exact scene holder.
    /// - Output: whether this request can use only that existing bound read source.
    /// - What: no foreign source, fabricated owner or oversized canonical tail.
    /// - Dependencies: scene source binding, native stamp and exact metadata keys.
    fileprivate var isBound: Bool {
        let scope = capture.scope, stamp = capture.nativeStamp, keys = capture.rawKeys
        return holder.ownerID == scope.owner.windowID
            && holder.source(sceneID: scope.owner.windowID, bridge: capture.bridge) === capture.source
            && capture.source.sceneID == scope.owner.windowID
            && capture.bridge.db.startupReadReceipt != nil
            && stamp.owner.windowID == scope.owner.windowID
            && stamp.owner.displayGeneration == scope.owner.displayGeneration
            && stamp.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8)
            && stamp.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8)
            && stamp.hydrationVisitID == scope.hydrationVisitID
            && stamp.sourceRevision == scope.sourceRevision
            && capture.witness == nil && capture.windowStart >= 0 && (1...60).contains(keys.count)
            && keys.allSatisfy({ !$0.id.isEmpty && ["user", "assistant", "system"].contains($0.role) })
            && Set(keys.map { Data($0.id.utf8) }).count == keys.count
    }
}

/// At most one staged adjacent cursor page at a time. This state owns neither a scroll
/// anchor nor presentation permission: a future native caller must separately
/// authorize any actual insertion. No canonical actions or page apply hooks.
@MainActor
@Observable
package final class PassiveInlineHistoryState {
    package enum Phase: Equatable {
        case idle
        case preparing
        case ready
        case reading
        case staged
        case transferred
        case complete
        case unavailable
    }

    fileprivate struct Identity: Equatable {
        let holder: ObjectIdentifier
        let source: ObjectIdentifier
        let bridge: ObjectIdentifier
        let scope: PassiveVisualHistoryScope
        let rawKeys: [PassiveVisualHistoryResidentKey]
        let windowStart: Int
        let nativeStamp: PassiveLazyPrependStamp
        let includePreviewText: Bool

        @MainActor
        init(_ request: PassiveInlineHistoryRequest) {
            let capture = request.capture
            holder = ObjectIdentifier(request.holder)
            source = ObjectIdentifier(capture.source)
            bridge = ObjectIdentifier(capture.bridge)
            scope = capture.scope
            rawKeys = capture.rawKeys
            windowStart = capture.windowStart
            nativeStamp = capture.nativeStamp
            includePreviewText = request.includePreviewText
        }
    }

    /// A control for the single exact prepared adjacent read of this visit.
    /// Neither a bare UUID nor a matching saved row can recreate this permit.
    package struct ReadPermit: Equatable {
        fileprivate let visit: UUID
        fileprivate let token: UUID
        fileprivate let identity: Identity
        fileprivate let predecessorPageID: UUID?
    }

    /// Immutable page from this exact prepared visit. Transfer gives neither
    /// native position authority nor any canonical message/action authority.
    package struct StagedPage {
        package let id: UUID
        package let scope: PassiveVisualHistoryScope
        package let nativeStamp: PassiveLazyPrependStamp
        package let rows: [PassiveVisualHistoryRow]
        package let logicalRowCount: Int
        package let unreadPrefixCount: Int
    }

    private struct Preparation: Sendable {
        let opening: PassiveVisualHistorySource.Opening
        let plan: PassiveVisualHistoryOrdinaryNavigationPlan
    }

    private struct Prepared {
        let token: UUID
        let opening: PassiveVisualHistorySource.Opening
        let receipt: PassiveVisualHistoryOrdinaryNavigationReceipt
    }

    package private(set) var phase: Phase = .idle
    package private(set) var intervalRowCount: Int?
    package private(set) var missingRowCount = 0
    package private(set) var unreadPrefixCount = 0
    package private(set) var stagedRows: [PassiveVisualHistoryRow] = []
    package private(set) var stagedPageID: UUID?
    @ObservationIgnored private var identity: Identity?
    @ObservationIgnored private weak var boundHolder: WorkspacePassiveVisualHistoryPresentation?
    @ObservationIgnored private weak var boundSource: PassiveVisualHistorySource?
    @ObservationIgnored private weak var boundBridge: DatabaseBridge?
    @ObservationIgnored private var prepared: Prepared?
    @ObservationIgnored private var stagedOpening: PassiveVisualHistorySource.Opening?
    @ObservationIgnored private var transferredPageID: UUID?
    @ObservationIgnored private var transferredPermitToken: UUID?
    @ObservationIgnored private var activePermitToken: UUID?
    @ObservationIgnored private var firstReceipt: PassiveVisualHistoryRowReceipt?
    package var stagedInterval: PassiveVisualHistoryInterval? { phase == .staged ? stagedOpening?.interval : nil }
    @ObservationIgnored private var olderCursor: PassiveVisualHistoryCursor?
    @ObservationIgnored private var stagedOlderCursor: PassiveVisualHistoryCursor?
    @ObservationIgnored private var continuationToken = UUID()
    @ObservationIgnored private var visitID = UUID()
    @ObservationIgnored private var readID = UUID()

    package init() {}

    /// Read-only metadata identity for scene-local derivative cache timing.
    var cacheOwnershipVisitID: UUID { visitID }

    /// - Input: actual current owner and its exact existing local raw suffix.
    /// - Output: metadata-only interval and one optional bounded predecessor plan.
    /// - What: an unchanged visit cannot retry, and no saved prose is read here.
    /// - Dependencies: bound source, caller owner check and read identity.
    package func prepare(_ request: PassiveInlineHistoryRequest,
                         isCurrent: @MainActor () -> Bool) async {
        let originalVisit = visitID, originalRead = readID
        guard !Task.isCancelled, request.isBound, isCurrent(), !Task.isCancelled, request.isBound,
              originalVisit == visitID, originalRead == readID else { return }
        let wanted = Identity(request)
        guard identity != wanted || !boundObjectsMatch(request) else { return }
        cancel()
        identity = wanted
        boundHolder = request.holder
        boundSource = request.capture.source
        boundBridge = request.capture.bridge
        phase = .preparing
        let visit = visitID, id = readID
        let source = request.capture.source, scope = wanted.scope
        let keys = wanted.rawKeys, start = wanted.windowStart
        let read = Task.detached(priority: .utility) { () -> Preparation? in
            guard !Task.isCancelled else { return nil }
            do {
                guard let opening = try source.open(scope: scope),
                      let plan = try source.prepareOrdinaryNavigation(opening: opening, currentScope: scope,
                          residentSuffix: keys, residentWindowStart: start) else { return nil }
                return .init(opening: opening, plan: plan)
            } catch { return nil } // unreadable or stale local proof cannot enable inline history
        }
        let result = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard accepts(request, identity: wanted, visit: visit, id: id,
                      phase: .preparing, isCurrent: isCurrent) else { return }
        guard let result, openingIsCurrent(result.opening, request: request), !Task.isCancelled else {
            invalidate()
            return
        }
        let missing = max(0, result.opening.interval.rowCount - keys.count)
        switch result.plan {
        case .complete(let first):
            guard missing == 0, first == keys.count - result.opening.interval.rowCount else {
                invalidate()
                return
            }
            intervalRowCount = result.opening.interval.rowCount
            phase = .complete
        case .preceding(let receipt):
            guard missing > 0, receipt.rowCount == min(missing, 40),
                  receipt.matchesResidentSuffix(keys, windowStart: start),
                  receipt.predecessorIDs.count == receipt.rowCount else {
                invalidate()
                return
            }
            intervalRowCount = result.opening.interval.rowCount
            missingRowCount = missing
            unreadPrefixCount = missing
            prepared = .init(token: UUID(), opening: result.opening, receipt: receipt)
            phase = .ready
        }
    }

    /// - Input: the exact current metadata-ready visit and owner.
    /// - Output: a one-use permit for the existing adjacent saved-row read.
    /// - What: no data read, new selection or automatic retry on expired proof.
    /// - Dependencies: original source epoch and current bound identity.
    package func readPermit(_ request: PassiveInlineHistoryRequest,
                            isCurrent: @MainActor () -> Bool) -> ReadPermit? {
        let wanted = Identity(request)
        guard let prepared, accepts(request, identity: wanted, visit: visitID, id: readID,
                                    phase: .ready, isCurrent: isCurrent) else { return nil }
        guard openingIsCurrent(prepared.opening, request: request) else {
            invalidate()
            return nil
        }
        return .init(visit: visitID, token: prepared.token, identity: wanted, predecessorPageID: nil)
    }

    /// - Input: a captured explicit read permit, same actual scene and local owner.
    /// - Output: one staged bounded read-only adjacent page, never a mounted body.
    /// - What: consume before suspension; recheck source/epoch/IDs at delivery.
    /// - Dependencies: exact prepared metadata receipt and existing passive source.
    package func readAdjacent(_ permit: ReadPermit, request: PassiveInlineHistoryRequest,
                              isCurrent: @MainActor () -> Bool) async {
        let wanted = Identity(request)
        guard permit.identity == wanted, permit.visit == visitID, permit.predecessorPageID == nil,
              let prepared, permit.token == prepared.token,
              accepts(request, identity: wanted, visit: permit.visit, id: readID,
                      phase: .ready, isCurrent: isCurrent) else { return }
        guard openingIsCurrent(prepared.opening, request: request) else {
            invalidate()
            return
        }
        activePermitToken = permit.token
        phase = .reading
        readID = UUID()
        let id = readID
        let source = request.capture.source, scope = wanted.scope
        let keys = wanted.rawKeys, start = wanted.windowStart
        let opening = prepared.opening, count = prepared.receipt.rowCount
        let includePreviewText = request.includePreviewText
        let read = Task.detached(priority: .utility) { () -> PassiveVisualHistoryAdjacentPrefix? in
            guard !Task.isCancelled else { return nil }
            do {
                return try source.readAdjacentPrefix(opening: opening, currentScope: scope,
                    residentSuffix: keys, residentWindowStart: start, rowLimit: count,
                    includePreviewText: includePreviewText)
            } catch { return nil } // no fallback to canonical loading or a different source
        }
        let adjacent = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard accepts(request, identity: wanted, visit: permit.visit, id: id,
                      phase: .reading, isCurrent: isCurrent) else { return }
        guard let adjacent, openingIsCurrent(opening, request: request),
              exactPage(adjacent, receipt: prepared.receipt, keys: keys), !Task.isCancelled else {
            invalidate()
            return
        }
        stage(adjacent.page, opening: opening)
        self.prepared = nil
    }

    /// - Input: current transferred preview frontier and explicit next older inspection.
    /// - Output: one permit for its source-issued older cursor, never a new opening.
    /// - What: the logical latest-ten range stays unchanged while rows materialize in bounded pages.
    /// - Dependencies: exact page receipt, original DB epoch and local owner.
    package func continuationPermit(pageID: UUID, request: PassiveInlineHistoryRequest,
                                    includingEarlier: Bool = false, isCurrent: @MainActor () -> Bool) -> ReadPermit? {
        let wanted = Identity(request)
        let allowEarlier = includingEarlier && firstReceipt.map {
            $0.index <= 0 && wanted.windowStart - missingRowCount + $0.index > 0
        } == true
        guard transferredPageID == pageID, allowEarlier || (unreadPrefixCount > 0 && olderCursor != nil),
              isTransferredPageCurrent(pageID, request: request, isCurrent: isCurrent) else { return nil }
        return .init(visit: visitID, token: continuationToken, identity: wanted, predecessorPageID: pageID)
    }

    /// - Input: exact one-use continuation receipt from the currently displayed older frontier.
    /// - Output: one staged contiguous page immediately before that frontier.
    /// - What: no generic latest read, new interval, canonical operation or implicit retry.
    /// - Dependencies: original source opening, issued cursor, index range and owner.
    package func readContinuation(_ permit: ReadPermit, request: PassiveInlineHistoryRequest,
                                  isCurrent: @MainActor () -> Bool) async {
        let wanted = Identity(request)
        guard let previous = permit.predecessorPageID, previous == transferredPageID,
              permit.token == continuationToken, permit.visit == visitID, permit.identity == wanted,
              let opening = stagedOpening, let first = firstReceipt,
              isTransferredPageCurrent(previous, request: request, isCurrent: isCurrent)
              else { return }
        let cursor = olderCursor, frontier = first.index
        let count = min(40, frontier > 0 ? frontier : wanted.windowStart - missingRowCount + frontier)
        guard count > 0, frontier <= 0 || cursor != nil else { return }
        activePermitToken = permit.token
        continuationToken = UUID()
        phase = .reading
        readID = UUID()
        let id = readID
        let source = request.capture.source, scope = wanted.scope
        let includePreviewText = request.includePreviewText
        let read = Task.detached(priority: .utility) { () -> PassiveVisualHistoryPage? in
            guard !Task.isCancelled else { return nil }
            do {
                if frontier <= 0 {
                    return try source.readEarlierInlinePage(opening: opening, currentScope: scope,
                        before: first, count: count, includePreviewText: includePreviewText)
                }
                return try source.readPage(opening: opening, currentScope: scope, direction: .older,
                    cursor: cursor, rowLimit: count, includePreviewText: includePreviewText)
            } catch { return nil } // unreadable older proof authorizes no publication
        }
        let result = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
        guard accepts(request, identity: wanted, visit: permit.visit, id: id,
                      phase: .reading, isCurrent: isCurrent) else { return }
        guard let result, openingIsCurrent(opening, request: request), !Task.isCancelled,
              transferredPageID == previous, firstReceipt == first,
              result.rows.count == count, result.rows.map(\.index) == Array((frontier - count)..<frontier),
              (result.olderCursor != nil) == (frontier > count), (result.newerCursor != nil) == (frontier > 0),
              exactDistinct(result.rows, rawKeys: wanted.rawKeys) else {
            invalidate()
            return
        }
        stage(result, opening: opening)
    }

    /// - Input: verified one contiguous page from this visit.
    /// - Output: one staged transfer token and its actual source-issued older cursor.
    /// - What: displayed frontier does not advance until native admission consumes the page.
    /// - Dependencies: original opening and page receipt.
    private func stage(_ page: PassiveVisualHistoryPage, opening: PassiveVisualHistorySource.Opening) {
        stagedRows = page.rows
        stagedPageID = UUID()
        stagedOpening = opening
        stagedOlderCursor = page.olderCursor
        phase = .staged
    }

    /// - Input: exact page of this still-bound read visit; a separately verified native admission.
    /// - Output: transfer one bounded page to the local presenter, once.
    /// - What: verify the original DB epoch even after staging; no native or canonical mutation.
    /// - Dependencies: exact staged identity, opening and caller native owner proof.
    package func takeStagedPage(_ pageID: UUID, request: PassiveInlineHistoryRequest,
                                isCurrent: @MainActor () -> Bool) -> StagedPage? {
        let wanted = Identity(request)
        guard stagedPageID == pageID, let opening = stagedOpening,
              accepts(request, identity: wanted, visit: visitID, id: readID,
                      phase: .staged, isCurrent: isCurrent) else { return nil }
        guard openingIsCurrent(opening, request: request), !Task.isCancelled else {
            invalidate()
            return nil
        }
        guard let first = stagedRows.first, let count = intervalRowCount,
              let token = activePermitToken, first.index == (firstReceipt?.index ?? unreadPrefixCount) - stagedRows.count else { return nil }
        let page = StagedPage(id: pageID, scope: wanted.scope, nativeStamp: wanted.nativeStamp,
                              rows: stagedRows, logicalRowCount: count, unreadPrefixCount: max(0, first.index))
        firstReceipt = first.receipt
        unreadPrefixCount = max(0, first.index)
        olderCursor = stagedOlderCursor
        stagedRows = []
        stagedPageID = nil
        stagedOlderCursor = nil
        transferredPageID = pageID
        transferredPermitToken = token
        activePermitToken = nil
        continuationToken = UUID()
        phase = .transferred
        return page
    }

    /// - Input: one previously transferred exact page and original current scene.
    /// - Output: whether the read epoch still authorizes a local native acknowledgement.
    /// - What: matching bytes cannot recover stale ownership; no second page transfer.
    /// - Dependencies: original opening and callback-reentrancy guard.
    package func isTransferredPageCurrent(_ pageID: UUID, request: PassiveInlineHistoryRequest,
                                          isCurrent: @MainActor () -> Bool) -> Bool {
        let wanted = Identity(request)
        guard transferredPageID == pageID, let opening = stagedOpening,
              accepts(request, identity: wanted, visit: visitID, id: readID,
                      phase: .transferred, isCurrent: isCurrent) else { return false }
        guard openingIsCurrent(opening, request: request), !Task.isCancelled else {
            invalidate()
            return false
        }
        return true
    }

    /// - Input: current rendered frontier and its original bound request.
    /// - Output: source/write-epoch authorization without any observable mutation during body rendering.
    /// - What: prior rows remain readable while their next page is only reading/staged; expired data never renders.
    /// - Dependencies: exact source instance, visit and original local database generation.
    package func isPresentationCurrent(_ pageID: UUID, request: PassiveInlineHistoryRequest) -> Bool {
        let wanted = Identity(request)
        // transferredPageID/opening are retired together on invalidation.
        // Do not observe the transient reading/staged phase from SwiftUI's
        // existing page body: no published payload changed during that read.
        guard transferredPageID == pageID, identity == wanted, boundObjectsMatch(request),
              let opening = stagedOpening else { return false }
        let visit = visitID, read = readID
        return openingIsCurrent(opening, request: request) && visit == visitID && read == readID
            && transferredPageID == pageID
    }

    /// - Input: a canceled native publisher's exact prior read permit.
    /// - Output: retire only that permit's own still-bound visit.
    /// - What: release staged rows without revoking a newer A→B→A visit.
    /// - Dependencies: opaque read visit and original identity.
    package func discard(_ permit: ReadPermit, request: PassiveInlineHistoryRequest) {
        let wanted = Identity(request)
        guard permit.visit == visitID, permit.identity == wanted, identity == wanted,
              boundObjectsMatch(request) else { return }
        if let previous = permit.predecessorPageID, previous == transferredPageID,
           activePermitToken == permit.token || (phase == .transferred && continuationToken == permit.token) {
            // Actual movement cancels only this unshown continuation. The
            // previously proven visual frontier and cursor remain intact.
            readID = UUID()
            continuationToken = UUID()
            activePermitToken = nil
            stagedRows = []
            stagedPageID = nil
            stagedOlderCursor = nil
            phase = .transferred
        } else if activePermitToken == permit.token || prepared?.token == permit.token
                    || (phase == .transferred && transferredPermitToken == permit.token) {
            invalidate()
        }
    }

    /// - Input: departing exact transferred frontier and original source binding.
    /// - Output: retire only that displayed visit, including any detached continuation.
    /// - What: a stale page cannot clear a replacement scene that reopened the same chat.
    /// - Dependencies: immutable page token and original request objects.
    package func leavePresentation(pageID: UUID, request: PassiveInlineHistoryRequest) {
        guard transferredPageID == pageID, identity == Identity(request), boundObjectsMatch(request) else { return }
        cancel()
    }

    /// - Input: the current visit's dismissal, remount, input or source invalidation.
    /// - Output: no retained page, pending authorization or reusable visit.
    /// - What: old detached results cannot alter the next visit.
    /// - Dependencies: fresh identity and read IDs.
    package func cancel() {
        identity = nil
        boundHolder = nil
        boundSource = nil
        boundBridge = nil
        retire()
        phase = .idle
    }

    /// - Input: exact current request and completed read/control token.
    /// - Output: only still-current, bound, same-phase authority.
    /// - What: a stale callback cannot even invalidate a newer visit.
    /// - Dependencies: visit/read/phase and caller's own current owner guard.
    private func accepts(_ request: PassiveInlineHistoryRequest, identity wanted: Identity,
                         visit: UUID, id: UUID, phase expected: Phase,
                         isCurrent: @MainActor () -> Bool) -> Bool {
        guard matches(identity: wanted, visit: visit, id: id, phase: expected),
              boundObjectsMatch(request) else { return false }
        let allowed = !Task.isCancelled && request.isBound && isCurrent() && !Task.isCancelled && request.isBound
        guard matches(identity: wanted, visit: visit, id: id, phase: expected),
              boundObjectsMatch(request) else { return false }
        guard allowed, !Task.isCancelled else {
            invalidate()
            return false
        }
        return true
    }

    /// - Input: the original live request objects.
    /// - Output: true only for those same weakly held owner/source/bridge objects.
    /// - What: an allocator-reused object address cannot recreate a retired visit.
    /// - Dependencies: scene-bound reference identity.
    private func boundObjectsMatch(_ request: PassiveInlineHistoryRequest) -> Bool {
        boundHolder === request.holder && boundSource === request.capture.source
            && boundBridge === request.capture.bridge
    }

    /// - Input: exact stored identity, visit, read and phase.
    /// - Output: whether all still match.
    /// - What: never equate a replacement visit with the same logical chat.
    /// - Dependencies: opaque IDs and byte-exact captured scope/keys.
    private func matches(identity wanted: Identity, visit: UUID, id: UUID, phase expected: Phase) -> Bool {
        identity == wanted && visitID == visit && readID == id && phase == expected
    }

    /// - Input: exact bound original source and immutable opening.
    /// - Output: true only for its still-current local database generation/epoch.
    /// - What: unknown/read failure does not authorize a new source.
    /// - Dependencies: existing scope/write-stamp validation.
    private func openingIsCurrent(_ opening: PassiveVisualHistorySource.Opening,
                                  request: PassiveInlineHistoryRequest) -> Bool {
        guard request.isBound, opening.scope == request.capture.scope,
              request.capture.bridge.db.startupReadReceipt == opening.interval.generation else { return false }
        do { return try request.capture.source.isCurrent(opening: opening, currentScope: request.capture.scope) }
        catch { return false }
    }

    /// - Input: actual adjacent saved page and previously issued metadata receipt.
    /// - Output: true only for that exact bounded contiguous predecessor.
    /// - What: never publish resident duplication, missing/reordered rows or a different cursor boundary.
    /// - Dependencies: typed source receipt, interval indices and byte-exact IDs.
    private func exactPage(_ adjacent: PassiveVisualHistoryAdjacentPrefix,
                           receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
                           keys: [PassiveVisualHistoryResidentKey]) -> Bool {
        let page = adjacent.page, count = receipt.rowCount
        guard (1...40).contains(count), count <= missingRowCount,
              adjacent.receipt.rowCount == count,
              adjacent.receipt.residentWindowStart == receipt.residentWindowStart,
              page.rows.count == count,
              page.rows.map(\.index) == Array((missingRowCount - count)..<missingRowCount),
              (page.olderCursor != nil) == (missingRowCount > count),
              zip(page.rows, receipt.predecessorIDs).allSatisfy({
                  $0.0.messageID.utf8.elementsEqual($0.1.utf8)
              }) else { return false }
        return exactDistinct(page.rows, rawKeys: keys)
    }

    /// - Input: one contiguous verified source page and exact unmodified raw suffix.
    /// - Output: distinct page IDs byte-disjoint from the canonical raw rows.
    /// - What: a cursor's bounded page cannot synthesize a duplicate canonical row.
    /// - Dependencies: byte-exact stored keys; SQLite unique message IDs and contiguous interval proof.
    private func exactDistinct(_ rows: [PassiveVisualHistoryRow], rawKeys: [PassiveVisualHistoryResidentKey]) -> Bool {
        let resident = Set(rawKeys.map { Data($0.id.utf8) })
        let prefix = Set(rows.map { Data($0.messageID.utf8) })
        return prefix.count == rows.count && resident.isDisjoint(with: prefix)
    }

    /// - Input: expired current local proof.
    /// - Output: no staged rows or permit; same identity cannot loop on retry.
    /// - What: preserve only the identity tombstone until explicit leave.
    /// - Dependencies: visit/read retirement.
    private func invalidate() {
        retire()
        phase = .unavailable
    }

    /// - Input: none. - Output: reset all passive read metadata and staged rows.
    /// - What: rotates both opaque IDs, never touches canonical or native state.
    /// - Dependencies: UUID.
    private func retire() {
        visitID = UUID()
        readID = UUID()
        prepared = nil
        stagedOpening = nil
        transferredPageID = nil
        transferredPermitToken = nil
        activePermitToken = nil
        firstReceipt = nil
        olderCursor = nil
        stagedOlderCursor = nil
        continuationToken = UUID()
        intervalRowCount = nil
        missingRowCount = 0
        unreadPrefixCount = 0
        stagedRows = []
        stagedPageID = nil
    }
}
