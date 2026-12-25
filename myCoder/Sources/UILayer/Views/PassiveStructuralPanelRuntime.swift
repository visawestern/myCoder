import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Runtime of one ChatPanel's optional bounded eager structural presentation.
/// Only the view's passive publication changes; MessageStore retains every
/// canonical row and all of its operational owners. Only bounded capture
/// data is retained during the one asynchronous read; the installed view state
/// retains IDs/receipts rather than message payloads.
@MainActor
package final class PassiveStructuralPanelRuntime {
    package typealias Stamp = PassiveEagerRevealAnchorController.Stamp
    package struct Scope: Equatable, Sendable {
        package let owner: ChatTurnDisplayPolicy.Owner
        package let projectRoot: String
        package let hydrationVisitID: UUID
    }
    package struct Publication: Equatable {
        package let stamp: Stamp
        package let ids: [String]
    }
    package struct NavigationAuthority {
        package let ticket: PassiveChatPresentationWindow.NavigationTicket
        package let interactionID: UUID
    }
    package enum NavigationIntent {
        case navigator
        case focus(UUID)
        case bridge(UnitPoint)
    }
    package struct FreshReadRequest {
        var intent: PassiveFreshOpeningIntent
        let scope: PassiveFreshOpeningIntent.Scope
        let bridge: DatabaseBridge
    }
    package struct CompletedFreshRead {
        var request: FreshReadRequest
        let result: PassiveLocalOpeningReadResult
    }
    package struct PendingNavigation {
        package let authority: NavigationAuthority
        package let intent: NavigationIntent
    }

    package let anchor = PassiveEagerRevealAnchorController()
    package var scope: Scope?
    package var window: PassiveChatPresentationWindow?
    package var initiallyHiddenRawIDs: Set<String> = []
    package var desired: Publication?
    package var published: Publication?
    package var revision = UUID()
    package var sourceRevision = UUID()
    package var installedSourceRevision: UUID?
    /// A native layout transition is not accepted until its exact correction succeeds.
    package var provisionalInitialTrim: Stamp?
    package var expectedCorrection: Stamp?
    package var validatedCorrectionPublication: Stamp?
    /// ID-only previously accepted presentation, retained only until the new
    /// ordinary prepend has actually been issued by the first body.
    package var previousAcknowledgedWindow: PassiveChatPresentationWindow?
    package var frameSubmissionID: UUID?
    package var lastObservedBridgeInput: Date?
    package var observedLiveScroll = false
    package var attempted = false
    package var interacted = false
    package var interactionID = UUID()
    package var readID: UUID?
    package var readTask: Task<Void, Never>?
    package var pendingNavigation: PendingNavigation?
    /// Bounded same-read witness, retained only until the first nonempty body.
    package var completedFreshRead: CompletedFreshRead?
    package var lastCompletedFreshOpeningID: UUID?
    package var hasPublishedNonemptyBody = false
    /// Fresh opening has no old viewport. Unknown first native layout or
    /// reader input exposes the canonical feed before older paging.
    package var freshInitialStamp: Stamp?

    package init() {}

    /// - Input: next exact display scope or nil.
    /// - Output: old owner state canceled and new empty scope.
    /// - What: rotate display-source receipts; retain nothing from stale mount.
    /// - Dependencies: local anchor controller and read task.
    package func enter(_ next: Scope?) {
        guard scope != next else { return }
        cancelRead()
        anchor.invalidateFrames()
        scope = next
        window = nil
        initiallyHiddenRawIDs = []
        desired = nil
        published = nil
        revision = UUID()
        sourceRevision = UUID()
        installedSourceRevision = nil
        provisionalInitialTrim = nil
        expectedCorrection = nil
        completedFreshRead = nil
        lastCompletedFreshOpeningID = nil
        hasPublishedNonemptyBody = false
        freshInitialStamp = nil
        validatedCorrectionPublication = nil
        previousAcknowledgedWindow = nil
        frameSubmissionID = nil
        lastObservedBridgeInput = nil
        observedLiveScroll = false
        attempted = false
        interacted = false
        interactionID = UUID()
        pendingNavigation = nil
    }

    /// - Input: canonical source publisher event.
    /// - Output: new source/interaction identity; in-flight receipt canceled.
    /// - What: invalidate unacknowledged geometry and delayed navigation on same-ID data updates.
    /// - Dependencies: local publication state and cancellation.
    package func sourceChanged() {
        interactionID = UUID()
        cancelRead()
        sourceRevision = UUID()
        frameSubmissionID = nil
        cancelFreshOpening()
        if provisionalInitialTrim != nil || expectedCorrection != nil || freshInitialStamp != nil {
            discardPendingProjection()
        }
        // A later source publisher invalidates even the completed same-read
        // witness. The one-shot initial proof cannot be re-sealed.
        anchor.cancel()
        pendingNavigation = nil
    }

    /// - Input: new native correction stamp and optional prior acknowledged window.
    /// - Output: one pending publication authority.
    /// - What: track a tentative layout transition until body and actual native frame ack.
    /// - Dependencies: native correction stamp and ID-only prior window.
    package func expectCorrection(_ stamp: Stamp, previousWindow: PassiveChatPresentationWindow? = nil) {
        expectedCorrection = stamp
        validatedCorrectionPublication = nil
        previousAcknowledgedWindow = previousWindow
    }

    /// A canceled ordinary prepend that has not yet reached a view body
    /// can keep the already acknowledged window. This is not re-hiding a
    /// rendered prefix: the new presented IDs were never issued.
    /// - Input: unacknowledged correction and exact old publication.
    /// - Output: old accepted view window or nil.
    /// - What: retain the old suffix only if new IDs were never issued and source/owner/layout match.
    /// - Dependencies: exact desired/published IDs and source revision.
    package func cancelUnpublishedCorrection() -> PassiveChatPresentationWindow? {
        guard let expectedCorrection, validatedCorrectionPublication != expectedCorrection,
              let previous = previousAcknowledgedWindow,
              installedSourceRevision == sourceRevision,
              published?.stamp.owner == previous.owner, published?.stamp.revision == previous.revision,
              published?.stamp.layoutRevision == sourceRevision, published?.ids == previous.presentedIDs,
              desired == published else {
            discardPendingProjection()
            return nil
        }
        self.expectedCorrection = nil
        provisionalInitialTrim = nil
        validatedCorrectionPublication = nil
        previousAcknowledgedWindow = nil
        frameSubmissionID = nil
        pendingNavigation = nil
        window = previous
        return previous
    }

    /// - Input: current panel runtime.
    /// - Output: no hidden window or pending native authority.
    /// - What: fail open all canonical rows; clear only passive state.
    /// - Dependencies: local publication and navigation receipts.
    package func discardPendingProjection() {
        completedFreshRead = nil
        freshInitialStamp = nil
        provisionalInitialTrim = nil
        expectedCorrection = nil
        validatedCorrectionPublication = nil
        previousAcknowledgedWindow = nil
        window = nil
        installedSourceRevision = nil
        initiallyHiddenRawIDs = []
        pendingNavigation = nil
        frameSubmissionID = nil
        desired = nil
        published = nil
        revision = UUID()
    }

    /// - Input: genuine or conservative reader interaction signal.
    /// - Output: new interaction ticket and old pending work canceled.
    /// - What: never retain an unaccepted trim; keep prior accepted prefix only prepublication.
    /// - Dependencies: pending correction lifecycle and anchor controller.
    package func noteInteraction() {
        interactionID = UUID()
        interacted = true
        cancelRead()
        cancelFreshOpening()
        if freshInitialStamp != nil {
            discardPendingProjection()
        } else if provisionalInitialTrim != nil || expectedCorrection != nil {
            _ = cancelUnpublishedCorrection()
        }
        anchor.cancel()
        pendingNavigation = nil
    }

    /// - Input: exact departing passive owner.
    /// - Output: all matching owner-local state reset; foreign callback ignored.
    /// - What: prevent an old mount from clearing a later display.
    /// - Dependencies: enter(scope:).
    package func disappear(expectedOwner: ChatTurnDisplayPolicy.Owner?) {
        guard let expectedOwner, scope?.owner == expectedOwner else { return }
        enter(nil)
    }

    /// - Input: exact owned completed local opening request and its original same-read witness.
    /// - Output: one pending first-body proof candidate, or false.
    /// - What: production caller invokes this only after ordinary cleanup;
    ///   record the exact completed source revision once, never re-complete
    ///   stale or already-published/interaction-invalidated evidence.
    /// - Dependencies: typed opening intent and bounded read result.
    package func acceptCompletedFreshRead(_ request: FreshReadRequest,
                                           result: PassiveLocalOpeningReadResult) -> Bool {
        var request = request
        let expected = request.scope
        guard completedFreshRead == nil, lastCompletedFreshOpeningID != expected.openingID,
              !hasPublishedNonemptyBody, !interacted,
              let scope, scope.owner == expected.owner,
              scope.owner.chatID.utf8.elementsEqual(expected.owner.chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(expected.projectRoot.utf8),
              scope.hydrationVisitID == expected.hydrationVisitID,
              result.request.sessionID.utf8.elementsEqual(expected.owner.chatID.utf8),
              result.request.openingID == expected.openingID,
              result.request.hydrationVisitID == expected.hydrationVisitID,
              !result.read.messages.isEmpty, result.read.messages.count <= 250,
              result.totalMessageCount >= result.read.messages.count, result.totalMessageCount <= 250,
              let witness = result.read.witness,
              request.bridge.db.startupReadReceipt == witness.databaseGeneration,
              request.intent.complete(scope: expected, sourceRevision: sourceRevision) else { return false }
        lastCompletedFreshOpeningID = expected.openingID
        completedFreshRead = .init(request: request, result: result)
        return true
    }

    /// - Input: actual owner-local eager controller, stamp and exact presented IDs.
    /// - Output: true only at the current physical bottom with the latest row visible.
    /// - What: fresh opening intent is never physical viewport proof; one
    ///   actual pixel above the bottom is not an accepted first publication.
    /// - Dependencies: native local visibleAnchor and exact latest row identity.
    package static func freshInitialNativeBottomConfirmed(controller: PassiveEagerRevealAnchorController,
                                                            stamp: Stamp, presentedIDs: [String]) -> Bool {
        guard let last = presentedIDs.last,
              let local = controller.visibleAnchor(stamp: stamp, presentedIDs: presentedIDs) else { return false }
        return local.isAtPhysicalBottom && local.visibleIDs.contains(last)
    }

    /// - Input: current local opening lifecycle cancellation.
    /// - Output: no retained unconsumed fresh read witness.
    /// - What: user input, new opening and leaving scope cannot resurrect an
    ///   earlier same-read initial-view proof.
    /// - Dependencies: bounded completed witness.
    package func cancelFreshOpening() {
        completedFreshRead = nil
    }

    /// - Input: first actual nonempty body of this exact passive visit.
    /// - Output: the visit cannot ever be treated as a fresh opening again.
    /// - What: release original raw read witness whether admission succeeded
    ///   or failed; accepted window retains only IDs and ordinary receipts.
    /// - Dependencies: fresh one-shot admission state.
    package func noteFreshNonemptyPublication() {
        hasPublishedNonemptyBody = true
        completedFreshRead = nil
    }

    /// - Input: current isolated read task.
    /// - Output: task canceled and request identity removed.
    /// - What: an old asynchronous SQLite result cannot be admitted.
    /// - Dependencies: Task cancellation and read ID.
    package func cancelRead() {
        readTask?.cancel()
        readTask = nil
        readID = nil
    }
}
