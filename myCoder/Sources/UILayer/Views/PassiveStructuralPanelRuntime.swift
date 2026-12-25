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
        if provisionalInitialTrim != nil || expectedCorrection != nil { discardPendingProjection() }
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
        if provisionalInitialTrim != nil || expectedCorrection != nil {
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
