import AppKit
import Foundation
import Observation
import SwiftUI
import MyCoderServices
import MyCoderCore
import MyCoderStorage

/// One scene-local presentation transaction for an already bounded saved
/// prefix. It never owns a MessageStore, the normal paging operation, a
/// provider context, an active message action or any remote scroll command.
@MainActor
@Observable
package final class PassiveInlineHistoryAnchorTransaction {
    package enum Outcome: Equatable {
        case idle
        case reading
        case awaitingBody
        case restoring
        case preserved
        case cancelled
        case retainedUnconfirmed
    }

    package struct Reservation {
        package let id: UUID
        package let permit: PassiveInlineHistoryState.ReadPermit
    }

    private struct Pending {
        let reservation: Reservation
        let request: PassiveInlineHistoryRequest
        let state: PassiveInlineHistoryState
        let runtime: PassiveLazyPrependRuntime
        let registry: PassiveLazyRowRegistry
        let target: PassiveInlineHistoryAnchorTarget
        let priorPageID: UUID?
        let ledger: PassiveChatRemountLedger
        let origin: PassiveLazyPrependScrollOrigin
        let anchor: PassiveLazyNativeRowSample
        let viewportEpoch: UInt64
        let lastUserScrollAt: Date?
        var pageID: UUID?
        var deadline: ContinuousClock.Instant?
        var bodyCurrent: (@MainActor () -> Bool)?
        var proxy: (@MainActor (PassiveInlineHistoryAnchorTarget, UnitPoint) -> Void)?
        var proxyIssued = false
        var confirmationPending = false
    }

    package private(set) var outcome: Outcome = .idle
    private struct Authority {
        let state: PassiveInlineHistoryState
        let request: PassiveInlineHistoryRequest
    }

    package let previewRegistry = PassiveLazyRowRegistry()
    private var presentation: PassiveInlineHistoryPresentation?
    @ObservationIgnored private var authority: Authority?
    @ObservationIgnored private var revocationCheckID: UUID?

    package var publishedPage: PassiveInlineHistoryPresentation? {
        guard let presentation else { return nil }
        guard presentation.contentAuthorized, let authority,
              authority.state.isPresentationCurrent(presentation.id, request: authority.request) else {
            return presentation.redacted()
        }
        return presentation
    }
    @ObservationIgnored package private(set) var lastPublishRejection: String?
    @ObservationIgnored private var pending: Pending?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var observer: UUID?
    @ObservationIgnored private var scheduledID: UUID?
    @ObservationIgnored private var visit = UUID()

    package init() {}

    package var currentReservationID: UUID? { pending?.reservation.id }
    package var hasPendingPresentation: Bool { pending != nil }

    /// - Input: immutable original local page scope and ordinary native stamp.
    /// - Output: only this exact scene's read-only page for its existing stack.
    /// - What: stale render or peer scope cannot display the transferred rows.
    /// - Dependencies: exact byte scope/native stamp and local owner.
    package func page(scope: PassiveVisualHistoryScope,
                      nativeStamp: PassiveLazyPrependStamp) -> PassiveInlineHistoryPresentation? {
        guard let publishedPage, sameVisibleVisit(publishedPage.scope, scope),
              nativeStamp.owner.windowID == scope.owner.windowID,
              nativeStamp.owner.displayGeneration == scope.owner.displayGeneration,
              nativeStamp.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              nativeStamp.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
              nativeStamp.hydrationVisitID == scope.hydrationVisitID else { return nil }
        // A changed source revision in the same physical reader must not
        // retract its old prefix mid-scroll or expose its expired prose.
        return publishedPage.scope == scope && publishedPage.nativeStamp == nativeStamp
            ? publishedPage : publishedPage.redacted()
    }

    /// - Input: captured and currently rendered scene/chat/root/hydration scopes.
    /// - Output: true only for the same exact physical history visit, excluding source revision.
    /// - What: geometry may survive a source update, never another chat or remount.
    /// - Dependencies: byte-identical owner and scope.
    private func sameVisibleVisit(_ previous: PassiveVisualHistoryScope, _ current: PassiveVisualHistoryScope) -> Bool {
        previous.owner.windowID == current.owner.windowID
            && previous.owner.displayGeneration == current.owner.displayGeneration
            && previous.owner.chatID.utf8.elementsEqual(current.owner.chatID.utf8)
            && previous.projectRoot.utf8.elementsEqual(current.projectRoot.utf8)
            && previous.sessionDirectory.utf8.elementsEqual(current.sessionDirectory.utf8)
            && previous.hydrationVisitID == current.hydrationVisitID
    }

    /// - Input: existing local scene, prepared metadata and actual visible native canonical row.
    /// - Output: one reservation before the detached existing adjacent read; no scroll or publication.
    /// - What: capture continuous native viewport epoch and exact local attachment without displacing stock.
    /// - Dependencies: canonical stamp, weak registry, lease, current scene and source.
    package func reserve(state: PassiveInlineHistoryState, request: PassiveInlineHistoryRequest,
                         runtime: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger,
                         scrollHandle: PassiveChatScrollHandle,
                         isCurrent: @MainActor () -> Bool) -> Reservation? {
        let originalVisit = visit
        let capture = request.capture
        guard pending == nil, publishedPage == nil, !Task.isCancelled, !runtime.hasPendingPage,
              runtime.registry.stamp == capture.nativeStamp, runtime.registry.isObservationVacant,
              scrollHandle.isDirectFixture || scrollHandle.sceneID == capture.scope.owner.windowID,
              !scrollHandle.isLiveScrolling,
              let anchor = runtime.registry.visibleAnchor(stamp: capture.nativeStamp, ledger: ledger),
              !anchor.isAtPhysicalBottom,
              capture.rawKeys.contains(where: { $0.id.utf8.elementsEqual(anchor.rowID.utf8) }),
              let viewport = ledger.currentLazyViewport(lease: anchor.lease),
              viewport.sample.mapping == anchor.mapping, viewport.sample.offsetY == anchor.offsetY,
              viewport.sample.maxOffsetY == anchor.maxOffsetY,
              let origin = PassiveLazyPrependScrollOrigin(handle: scrollHandle, mapping: anchor.mapping),
              origin.hasNoLiveStock(boundHandle: scrollHandle),
              visit == originalVisit else { return nil }
        let atInput = scrollHandle.lastUserScrollAt
        guard let permit = state.readPermit(request, isCurrent: isCurrent),
              visit == originalVisit, !Task.isCancelled, pending == nil, publishedPage == nil else { return nil }
        let reservation = Reservation(id: UUID(), permit: permit)
        let current = Pending(reservation: reservation, request: request, state: state, runtime: runtime,
                              registry: runtime.registry, target: .canonical(anchor.rowID), priorPageID: nil,
                              ledger: ledger, origin: origin, anchor: anchor,
                              viewportEpoch: viewport.epoch, lastUserScrollAt: atInput)
        guard oldPositionStillCurrent(current), runtime.registry.isObservationVacant else { return nil }
        pending = current
        outcome = .reading
        return reservation
    }

    /// - Input: exact reader inspection of the current transferred preview's near-top rows.
    /// - Output: one continuation reservation using its own native preview marker, never a canonical anchor.
    /// - What: preserve existing preview keys and source cursor independently of the active feed.
    /// - Dependencies: same scene, original boundary, source-issued predecessor and actual local geometry.
    package func reserveContinuation(pageID: UUID, state: PassiveInlineHistoryState,
                                     request: PassiveInlineHistoryRequest, runtime: PassiveLazyPrependRuntime,
                                     ledger: PassiveChatRemountLedger, scrollHandle: PassiveChatScrollHandle,
                                     includingEarlier: Bool = false, isCurrent: @MainActor () -> Bool) -> Reservation? {
        let originalVisit = visit, capture = request.capture
        guard pending == nil, let page = publishedPage, page.id == pageID, page.hasOlder || includingEarlier,
              authority?.state === state, !Task.isCancelled, !runtime.hasPendingPage,
              runtime.registry.stamp == capture.nativeStamp, previewRegistry.isObservationVacant,
              scrollHandle.isDirectFixture || scrollHandle.sceneID == capture.scope.owner.windowID,
              !scrollHandle.isLiveScrolling,
              let anchor = previewRegistry.visibleAnchor(stamp: page.previewStamp, ledger: ledger),
              !anchor.isAtPhysicalBottom, anchor.offsetY < anchor.viewportHeight * ChatWindowLogic.prefetchScreens,
              let target = page.target(nativeID: anchor.rowID),
              let viewport = ledger.currentLazyViewport(lease: anchor.lease),
              viewport.sample.mapping == anchor.mapping, viewport.sample.offsetY == anchor.offsetY,
              viewport.sample.maxOffsetY == anchor.maxOffsetY,
              let origin = PassiveLazyPrependScrollOrigin(handle: scrollHandle, mapping: anchor.mapping),
              origin.hasNoLiveStock(boundHandle: scrollHandle) else { return nil }
        let atInput = scrollHandle.lastUserScrollAt
        guard let permit = state.continuationPermit(pageID: pageID, request: request,
                                                    includingEarlier: includingEarlier, isCurrent: isCurrent),
              originalVisit == visit, pending == nil, presentation?.id == pageID, !Task.isCancelled else { return nil }
        let reservation = Reservation(id: UUID(), permit: permit)
        let current = Pending(reservation: reservation, request: request, state: state, runtime: runtime,
                              registry: previewRegistry, target: .preview(target), priorPageID: pageID,
                              ledger: ledger, origin: origin, anchor: anchor,
                              viewportEpoch: viewport.epoch, lastUserScrollAt: atInput)
        guard oldPositionStillCurrent(current), previewRegistry.isObservationVacant else { return nil }
        pending = current
        outcome = .reading
        return reservation
    }

    /// - Input: exactly reserved read, same still-bound owner and a staged bounded page.
    /// - Output: one immutable passive prefix publication; never a canonical insertion.
    /// - What: check original geometry, native epoch, local input and DB write epoch immediately before transfer.
    /// - Dependencies: exact state/read receipt and unchanged physical native anchor.
    @discardableResult
    package func publish(_ reservation: Reservation, state: PassiveInlineHistoryState,
                         request: PassiveInlineHistoryRequest,
                         isCurrent: @MainActor () -> Bool) -> Bool {
        lastPublishRejection = nil
        guard let current = pending, current.reservation.id == reservation.id,
              current.reservation.permit == reservation.permit, current.state === state,
              current.pageID == nil, presentation?.id == current.priorPageID else {
            lastPublishRejection = "reservation"
            return false
        }
        let previous = publishedPage
        if let prior = current.priorPageID, (previous?.id != prior || previous?.contentAuthorized != true) {
            lastPublishRejection = "prior-source"
            finish(accepted: false)
            return false
        }
        if let denial = oldPositionDenial(current) {
            lastPublishRejection = "before-\(denial)"
            finish(accepted: false)
            return false
        }
        guard current.registry.isObservationVacant, let pageID = state.stagedPageID else {
            lastPublishRejection = "observer-or-stage"
            finish(accepted: false)
            return false
        }
        let transferred = state.takeStagedPage(pageID, request: request, isCurrent: {
            isCurrent() && self.pending?.reservation.id == reservation.id
                && self.oldPositionStillCurrent(current)
        })
        guard let page = transferred, pending?.reservation.id == reservation.id,
              current.registry.isObservationVacant, !Task.isCancelled else {
            lastPublishRejection = "transfer"
            if pending?.reservation.id == reservation.id, pending?.pageID == nil { finish(accepted: false) }
            return false
        }
        if let denial = oldPositionDenial(current) {
            lastPublishRejection = "after-\(denial)"
            finish(accepted: false)
            return false
        }
        let next: PassiveInlineHistoryPresentation
        if let previous {
            guard let extended = previous.prepending(page) else {
                lastPublishRejection = "frontier"
                finish(accepted: false)
                return false
            }
            next = extended
        } else {
            next = .initial(page)
            previewRegistry.enter(stamp: next.previewStamp)
        }
        var published = current
        published.pageID = page.id
        // Large pages may spend the entire correction budget in SwiftUI layout.
        // Bound the wait for a first body separately from native correction.
        let bodyDeadline = ContinuousClock.now + .seconds(2)
        published.deadline = bodyDeadline
        pending = published
        presentation = next
        previewRegistry.inlineText.record(page: next)
        authority = Authority(state: state, request: request)
        outcome = .awaitingBody
        scheduleExpiry(reservationID: reservation.id, at: bodyDeadline)
        return true
    }

    /// - Input: actual body acknowledgement of the exact transferred page, same local reader proxy.
    /// - Output: bounded native synchronization lease for this body only.
    /// - What: no command until actual native extent growth confirms the new layout.
    /// - Dependencies: transferred page/source epoch, same clip and a vacant local row observer.
    package func acknowledgeBody(pageID: UUID, isCurrent: @escaping @MainActor () -> Bool,
                                  proxy: @escaping @MainActor (String, UnitPoint) -> Void) {
        guard let current = pending, current.pageID == pageID, case .canonical = current.target else { return }
        acknowledgeInlineBody(pageID: pageID, isCurrent: isCurrent, proxy: { target, anchor in
            if case .canonical(let rowID) = target { proxy(rowID, anchor) }
        })
    }

    /// - Input: exact inline body page and its typed local ScrollViewReader target.
    /// - Output: one native synchronization, for either retained canonical or preview anchor.
    /// - What: no preview String can be addressed as an ordinary canonical row.
    /// - Dependencies: current source, stable viewport/input and distinct native registry.
    package func acknowledgeInlineBody(pageID: UUID, isCurrent: @escaping @MainActor () -> Bool,
                                        proxy: @escaping @MainActor (PassiveInlineHistoryAnchorTarget, UnitPoint) -> Void) {
        guard var current = pending, current.pageID == pageID,
              publishedPage?.id == pageID, current.bodyCurrent == nil else { return }
        let id = current.reservation.id
        guard live(current), !movedBeforeNewLayout(current), current.registry.isObservationVacant,
              current.state.isTransferredPageCurrent(pageID, request: current.request, isCurrent: isCurrent),
              pending?.reservation.id == id, pending?.bodyCurrent == nil, live(current) else {
            if pending?.reservation.id == id, pending?.bodyCurrent == nil { finish(accepted: false) }
            return
        }
        let correctionDeadline = ContinuousClock.now + .milliseconds(650)
        current.bodyCurrent = isCurrent
        current.proxy = proxy
        current.deadline = correctionDeadline
        pending = current
        scheduleExpiry(reservationID: id, at: correctionDeadline)
        guard let token = current.registry.observeCurrentBodyIfVacant(stamp: current.anchor.stamp,
            onChange: { [weak self] in self?.layoutChanged(pageID: pageID) }) else {
            finish(accepted: false)
            return
        }
        observer = token
        outcome = .restoring
        layoutChanged(pageID: pageID)
    }

    /// - Input: actual local remount/row layout transition for the exact body page.
    /// - Output: at most one coalesced next-main-turn validation.
    /// - What: no polling, global window lookup, repeated proxy or arbitrary timer-driven scroll.
    /// - Dependencies: exact page/reservation and existing native callbacks.
    package func layoutChanged(pageID: UUID) {
        scheduleRevocationCheck(pageID: pageID)
        guard let current = pending, current.pageID == pageID, current.bodyCurrent != nil,
              scheduledID == nil else { return }
        let id = current.reservation.id
        scheduledID = id
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scheduledID == id, self.pending?.reservation.id == id else { return }
            self.scheduledID = nil
            self.restore(id: id)
        }
    }

    /// - Input: actual user scroll, seek, competing action or departure's captured exact reservation.
    /// - Output: immediately retired native correction for that one visit.
    /// - What: NEVER follow the tail on reader input, never retract already shown rows and cause another jump.
    /// - Dependencies: exact reservation ID; a stale callback cannot cancel a successor.
    package func noteInteraction(reservationID: UUID) {
        guard pending?.reservation.id == reservationID else { return }
        finish(accepted: false)
    }

    /// - Input: the departing exact preview page or prepublication reservation.
    /// - Output: only that owned passive presentation is cleared.
    /// - What: no scroll, DB deletion, active data mutation or peer scene teardown.
    /// - Dependencies: immutable one-shot identities.
    package func leave(pageID: UUID?, reservationID: UUID?) {
        if let pageID {
            guard presentation?.id == pageID else { return }
        } else {
            guard publishedPage == nil, let reservationID, pending?.reservation.id == reservationID else { return }
        }
        finish(accepted: false)
        if let pageID, let authority {
            authority.state.leavePresentation(pageID: pageID, request: authority.request)
        }
        presentation = nil
        previewRegistry.inlineText.record(page: nil)
        authority = nil
        revocationCheckID = nil
        previewRegistry.enter(stamp: nil)
        outcome = .idle
    }

    /// - Input: captured prepublication native row and current attached viewport.
    /// - Output: true only with no physical move, transient away-return or layout epoch change.
    /// - What: one physical pixel of change vetoes, even if the same row remains visible.
    /// - Dependencies: exact marker/lease, viewport accounting and local gesture receipt.
    private func oldPositionStillCurrent(_ current: Pending) -> Bool {
        oldPositionDenial(current) == nil
    }

    /// - Input: captured local position and actual current native attachment.
    /// - Output: fixed nonpayload rejection reason, or nil for the exact accepted position.
    /// - What: diagnostic separates source, epoch and marker failures without broadening any gate.
    /// - Dependencies: original physical native receipt and bounded registry.
    private func oldPositionDenial(_ current: Pending) -> String? {
        let old = current.anchor
        guard live(current) else { return "owner" }
        guard let viewport = current.ledger.currentLazyViewport(lease: old.lease),
              viewport.epoch == current.viewportEpoch else { return "epoch" }
        guard let now = current.registry.sample(rowID: old.rowID, stamp: old.stamp, ledger: current.ledger),
              sameAttachment(now, old), now.markerID == old.markerID, !now.isAtPhysicalBottom else { return "row" }
        let pixel = 1 / old.scale
        guard current.ledger.lazyViewportEpoch == current.viewportEpoch else { return "epoch" }
        return abs(now.offsetY - old.offsetY) < pixel && abs(now.viewportY - old.viewportY) < pixel
            && abs(now.maxOffsetY - old.maxOffsetY) < pixel && abs(now.rowHeight - old.rowHeight) < pixel
            ? nil : "geometry"
    }

    /// - Input: postpublication, before actual new extent has arrived.
    /// - Output: a real physical input/away-return veto while geometry is otherwise still the old body.
    /// - What: neither one native pixel nor a changed prelayout viewport epoch can drive a delayed correction.
    /// - Dependencies: old signed position and local native viewport accounting.
    private func movedBeforeNewLayout(_ current: Pending) -> Bool {
        let old = current.anchor, pixel = 1 / old.scale
        guard let now = current.ledger.currentLazyViewport(lease: old.lease) else { return true }
        guard abs(now.sample.maxOffsetY - old.maxOffsetY) < pixel else { return false }
        return now.epoch != current.viewportEpoch || abs(now.sample.offsetY - old.offsetY) >= pixel
    }

    /// - Input: exact reservation and current native local ownership.
    /// - Output: true only while it has no conflicting page, stock compensation or reader input.
    /// - What: an actual viewport movement after publication may be its own layout; input evidence is separate.
    /// - Dependencies: original native stamp, attachment receipt and bounded monotonic deadline.
    private func live(_ current: Pending) -> Bool {
        let anchor = current.anchor, handle = current.origin.handle
        return !Task.isCancelled && current.deadline.map { ContinuousClock.now < $0 } != false
            && current.runtime.registry.stamp == current.request.capture.nativeStamp && !current.runtime.hasPendingPage
            && current.registry.stamp == anchor.stamp && current.registry.isAttached(sample: anchor, ledger: current.ledger)
            && current.origin.hasNoLiveStock(boundHandle: handle) && !handle.isLiveScrolling
            && handle.lastUserScrollAt == current.lastUserScrollAt
    }

    /// - Input: current native row sample and immutable original target.
    /// - Output: true only for the same physical local clip/scene/target ID.
    /// - What: after lazy rematerialization a new marker may represent the exact same row and attachment.
    /// - Dependencies: native mapping, scale and scope.
    private func sameAttachment(_ now: PassiveLazyNativeRowSample, _ old: PassiveLazyNativeRowSample) -> Bool {
        now.stamp == old.stamp && now.lease == old.lease && now.mapping == old.mapping
            && now.rowID.utf8.elementsEqual(old.rowID.utf8) && now.scale == old.scale
            && abs(now.viewportHeight - old.viewportHeight) < 1 / old.scale
    }

    /// - Input: real post-body layout event in this same local stack.
    /// - Output: at most one nonanimated local proxy and, if needed, one verified clip residual.
    /// - What: old pre-layout geometry cannot count as success; any conflicting input or source rejects.
    /// - Dependencies: actual extent growth, source epoch, current exact row and one-shot state.
    private func restore(id: UUID) {
        guard let current = pending, current.reservation.id == id, let pageID = current.pageID,
              let bodyCurrent = current.bodyCurrent, let proxy = current.proxy else { return }
        let anchor = current.anchor, ledger = current.ledger, registry = current.registry
        guard live(current), current.state.isTransferredPageCurrent(pageID, request: current.request,
              isCurrent: bodyCurrent), pending?.reservation.id == id, live(current),
              let viewport = ledger.currentLazyViewport(lease: anchor.lease),
              viewport.sample.mapping == anchor.mapping, viewport.sample.scale == anchor.scale else {
            if pending?.reservation.id == id { finish(accepted: false) }
            return
        }
        let pixel = 1 / anchor.scale
        // Body acknowledgement alone is not a new physical layout. Avoid
        // declaring success on a still-present old row before prefix insertion.
        guard viewport.sample.maxOffsetY - anchor.maxOffsetY >= pixel else {
            if movedBeforeNewLayout(current) { finish(accepted: false) }
            return
        }
        guard !viewport.sample.isAtPhysicalBottom else {
            finish(accepted: false)
            return
        }
        let found = registry.sample(rowID: anchor.rowID, stamp: anchor.stamp, ledger: ledger)
        if current.confirmationPending {
            finish(accepted: found.map { sameAttachment($0, anchor) && !$0.isAtPhysicalBottom
                && abs($0.viewportY - anchor.viewportY) < pixel } == true)
            return
        }
        if let now = found, sameAttachment(now, anchor), !now.isAtPhysicalBottom {
            let delta = now.viewportY - anchor.viewportY
            if abs(delta) < pixel {
                beginConfirmation(current, pageID: pageID)
                return
            }
            if current.proxyIssued {
                let target = now.offsetY + delta
                guard target.isFinite, target >= 0, now.maxOffsetY - target >= pixel else {
                    finish(accepted: false)
                    return
                }
                // Consume the residual before invoking AppKit: synchronous
                // layout notifications can never cause a second movement.
                beginConfirmation(current, pageID: pageID)
                if !registry.scroll(sample: now, targetOffset: target, ledger: ledger),
                   pending?.reservation.id == id { finish(accepted: false) }
                return
            }
        }
        guard !current.proxyIssued else { return }
        let denominator = anchor.viewportHeight - anchor.rowHeight
        let unitY = abs(denominator) >= pixel ? anchor.viewportY / denominator : 0
        guard unitY.isFinite else {
            finish(accepted: false)
            return
        }
        var issued = current
        issued.proxyIssued = true
        pending = issued
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { proxy(current.target, UnitPoint(x: 0.5, y: unitY)) }
        layoutChanged(pageID: pageID)
    }

    /// - Input: exact once-aligned row and current page.
    /// - Output: one independent next-turn native confirmation with no further scroll.
    /// - What: consuming correction first prevents reentrant layout from repeating it.
    /// - Dependencies: same reservation and actual new body.
    private func beginConfirmation(_ current: Pending, pageID: UUID) {
        var confirmed = current
        confirmed.confirmationPending = true
        pending = confirmed
        layoutChanged(pageID: pageID)
    }

    /// - Input: exact newly published reservation.
    /// - Output: bounded correction horizon and cancellation-only wake.
    /// - What: expiry cannot scroll, publish extra rows or affect a newer scene.
    /// - Dependencies: monotonic sleep and exact request identity.
    private func scheduleExpiry(reservationID: UUID, at deadline: ContinuousClock.Instant) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled, self.pending?.reservation.id == reservationID,
                  self.pending?.deadline == deadline else { return }
            self.finish(accepted: false)
        }
    }

    /// - Input: actual current body's viewport/source signal, even after correction finished.
    /// - Output: one coalesced source authority revalidation, never a native movement.
    /// - What: stale rows are hidden while keeping their mounted private geometry.
    /// - Dependencies: exact page and source write-epoch check.
    package func scheduleRevocationCheck(pageID: UUID) {
        guard presentation?.id == pageID, presentation?.contentAuthorized == true,
              revocationCheckID == nil else { return }
        revocationCheckID = pageID
        DispatchQueue.main.async { [weak self] in
            guard let self, self.revocationCheckID == pageID else { return }
            self.revocationCheckID = nil
            self.redactIfExpired(pageID: pageID)
        }
    }

    /// - Input: actual local source/owner change for the exact displayed page.
    /// - Output: revoke readable content, cursor and native preview marks without shrinking the reader's stack.
    /// - What: no delayed restore, user action or stale text; another scene or new page is unaffected.
    /// - Dependencies: exact page UUID and original source visit.
    package func revokeContent(pageID: UUID) {
        guard let current = presentation, current.id == pageID, current.contentAuthorized else { return }
        presentation = current.redacted()
        previewRegistry.inlineText.record(page: nil)
        previewRegistry.enter(stamp: nil)
        if let authority { authority.state.leavePresentation(pageID: pageID, request: authority.request) }
        if pending != nil { finish(accepted: false) }
        outcome = .retainedUnconfirmed
    }

    /// - Input: exact currently mounted preview page.
    /// - Output: permanently revoked content authority if its original source no longer matches.
    /// - What: no hidden text controls, no preview anchor and no geometric retraction.
    /// - Dependencies: original source state and immutable typed page.
    private func redactIfExpired(pageID: UUID) {
        guard let current = presentation, current.id == pageID, current.contentAuthorized else { return }
        guard let authority, authority.state.isPresentationCurrent(pageID, request: authority.request) else {
            revokeContent(pageID: pageID)
            return
        }
    }

    /// - Input: exact owned correction completion or local cancellation.
    /// - Output: only this reservation's metadata/observer/lease retired.
    /// - What: an already exposed prefix is retained without automatic retraction; no repeated scroll.
    /// - Dependencies: exact observation token and one bounded expiry.
    private func finish(accepted: Bool) {
        let current = pending
        pending = nil
        scheduledID = nil
        visit = UUID()
        if let observer { current?.registry.clearObservation(observer) }
        if let current, current.pageID == nil {
            current.state.discard(current.reservation.permit, request: current.request)
        }
        observer = nil
        expiry?.cancel()
        expiry = nil
        outcome = presentation == nil ? .cancelled : (accepted ? .preserved : .retainedUnconfirmed)
        if let pageID = presentation?.id { redactIfExpired(pageID: pageID) }
    }
}
