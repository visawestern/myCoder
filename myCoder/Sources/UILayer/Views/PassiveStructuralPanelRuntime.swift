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
    package struct IdlePoolRelease {
        package let stamp: Stamp
        package let removedDisplayIDs: Set<String>
        package let panelInteractionID: UUID
        package let oldAuthority: IdleAuthority
    }
    /// Exact prepared connection generation and non-owning bridge identity.
    /// A startup receipt is not a write epoch; current full stored-span proof
    /// is still required after the elapsed interval.
    package struct IdleDatabaseAuthority: Equatable, Sendable {
        package let bridgeIdentity: ObjectIdentifier
        package let generation: DatabaseStartupReadReceipt

        /// - Input: the exact bridge for this passive display.
        /// - Output: a prepared connection receipt or nil.
        /// - What: records identity without retaining a bridge or reading rows.
        /// - Dependencies: DatabaseManager.startupReadReceipt.
        package init?(bridge: DatabaseBridge) {
            guard let generation = bridge.db.startupReadReceipt else { return nil }
            bridgeIdentity = ObjectIdentifier(bridge)
            self.generation = generation
        }

        /// - Input: the current bridge.
        /// - Output: true only for the same prepared connection generation.
        /// - What: reject even identical rows after a connection replacement.
        /// - Dependencies: exact bridge identity and startup receipt.
        package func matches(_ bridge: DatabaseBridge) -> Bool {
            Self(bridge: bridge) == self
        }
    }
    package struct IdleAuthority: Equatable {
        package let publication: PassiveStructuralIdleDeadline.Publication
        package let viewportEpoch: UInt64
        package let panelInteractionID: UUID
        package let database: IdleDatabaseAuthority
    }
    package struct PendingNavigation {
        package let authority: NavigationAuthority
        package let intent: NavigationIntent
    }

    package let anchor = PassiveEagerRevealAnchorController()
    package var scope: Scope?
    package var window: PassiveChatPresentationWindow?
    package var initiallyHiddenRawIDs: Set<String> = []
    /// Exact original hidden display prefix; never expands with a later receipt.
    package var initiallyHiddenDisplayIDs: [String] = []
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
    package var idleDeadline = PassiveStructuralIdleDeadline()
    var idleDiagnosticCapture: PassiveIdleDiagnosticCapture?
    private var idleEncounterDatabase: IdleDatabaseAuthority?
    package var idleTicket: PassiveStructuralIdleDeadline.Ticket?
    package var idleAuthority: IdleAuthority?
    package var idleWakeTask: Task<Void, Never>?
    package var idleReadTask: Task<Void, Never>?
    package var pendingIdlePoolRelease: IdlePoolRelease?
    /// Distinguish an idle correction even if its release receipt is invalidated.
    package var expectedIdleTrimStamp: Stamp?
    /// Bounded same-read witness, retained only until the first nonempty body.
    package var completedFreshRead: CompletedFreshRead?
    package var lastCompletedFreshOpeningID: UUID?
    package var hasPublishedNonemptyBody = false
    /// A request for a new proof, never authority from a prior presentation.
    var returningTail: PassiveLocalOpeningReadResult?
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
        idleDiagnosticCapture = nil
        cancelRead()
        cancelIdle(keepEncounters: false)
        anchor.invalidateFrames()
        scope = next
        window = nil
        initiallyHiddenRawIDs = []
        initiallyHiddenDisplayIDs = []
        desired = nil
        published = nil
        revision = UUID()
        sourceRevision = UUID()
        installedSourceRevision = nil
        provisionalInitialTrim = nil
        expectedCorrection = nil
        expectedIdleTrimStamp = nil
        completedFreshRead = nil
        lastCompletedFreshOpeningID = nil
        hasPublishedNonemptyBody = false
        if returningTail?.request.hydrationVisitID != next?.hydrationVisitID { returningTail = nil }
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
        idleDiagnosticCapture = nil
        interactionID = UUID()
        cancelRead()
        sourceRevision = UUID()
        cancelIdle(keepEncounters: false)
        frameSubmissionID = nil
        cancelFreshOpening()
        if provisionalInitialTrim != nil || expectedCorrection != nil || expectedIdleTrimStamp != nil
            || freshInitialStamp != nil {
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
        cancelIdle(keepEncounters: true)
        pendingIdlePoolRelease = nil
        expectedIdleTrimStamp = nil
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
        expectedIdleTrimStamp = nil
        pendingIdlePoolRelease = nil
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
        cancelIdle(keepEncounters: false)
        completedFreshRead = nil
        freshInitialStamp = nil
        provisionalInitialTrim = nil
        expectedCorrection = nil
        expectedIdleTrimStamp = nil
        validatedCorrectionPublication = nil
        previousAcknowledgedWindow = nil
        window = nil
        installedSourceRevision = nil
        initiallyHiddenRawIDs = []
        initiallyHiddenDisplayIDs = []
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
        cancelIdle(keepEncounters: true)
        if freshInitialStamp != nil {
            discardPendingProjection()
        } else if provisionalInitialTrim != nil || expectedCorrection != nil || expectedIdleTrimStamp != nil {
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
              result.totalMessageCount >= result.read.messages.count, result.totalMessageCount <= 250 || result.isBoundedLazyOpening,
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

    /// - Input: whether exact same-visit viewport encounters remain usable.
    /// - Output: no scheduled/claimed idle work; no message mutation.
    /// - What: cancel both one wake and short read; retain only positively
    ///   observed same-source group IDs when explicitly requested.
    /// - Dependencies: monotonic idle deadline and task cancellation.
    package func cancelIdle(keepEncounters: Bool) {
        idleWakeTask?.cancel()
        idleWakeTask = nil
        idleReadTask?.cancel()
        idleReadTask = nil
        idleTicket = nil
        idleAuthority = nil
        pendingIdlePoolRelease = nil
        if keepEncounters { idleDeadline.cancelIdle() }
        else {
            idleDeadline.invalidate()
            idleEncounterDatabase = nil
        }
    }

    /// - Input: current prepared generation before recording real visible groups.
    /// - Output: one current encounter generation only.
    /// - What: invalidate earlier observations and claims on DB/bridge replacement,
    ///   even when there is no pending timer and the displayed IDs are identical.
    /// - Dependencies: cancelIdle and exact generation receipt.
    package func reconcileIdleEncounterDatabase(_ database: IdleDatabaseAuthority) {
        guard idleEncounterDatabase != database else { return }
        cancelIdle(keepEncounters: false)
        idleEncounterDatabase = database
    }

    /// - Input: the exact idle correction stamp and the current real bridge.
    /// - Output: true only while the pending idle native acknowledgement still owns its authority.
    /// - What: a connection reset or lost receipt between body and native
    ///   acknowledgement must not accept the shortened layout.
    /// - Dependencies: pending idle release, exact source and prepared DB generation.
    package func canAcknowledgeIdleTrim(stamp: Stamp, bridge: DatabaseBridge) -> Bool {
        guard expectedIdleTrimStamp == stamp, expectedCorrection == stamp, freshInitialStamp == nil,
              scope?.owner == stamp.owner, sourceRevision == stamp.layoutRevision,
              let release = pendingIdlePoolRelease, release.stamp == stamp,
              release.panelInteractionID == interactionID else { return false }
        return release.oldAuthority.database.matches(bridge)
    }

    /// - Input: exact ticket, native/panel authority and a lightweight wake-ID state binding.
    /// - Output: one cancellable monotonic wake, not a captured chat view or payload.
    /// - What: an unchanged sample never extends a deadline; the wake signals
    ///   only its ID, and the current view must independently re-read all facts.
    /// - Dependencies: ContinuousClock, weak local runtime and binding.
    package func scheduleIdleWake(ticket: PassiveStructuralIdleDeadline.Ticket, authority: IdleAuthority,
                                  signal: Binding<UUID?>) {
        guard idleTicket != ticket || idleAuthority != authority else { return }
        idleWakeTask?.cancel()
        idleReadTask?.cancel()
        idleReadTask = nil
        idleTicket = ticket
        idleAuthority = authority
        idleDiagnosticCapture?.recordArm(ticketID: ticket.id, due: ticket.due, groupCount: ticket.groupIDs.count)
        idleWakeTask = Task { @MainActor [weak self] in
            do { try await ContinuousClock().sleep(until: ticket.due) }
            catch { return }
            guard !Task.isCancelled, let self,
                  self.idleTicket == ticket, self.idleAuthority == authority else { return }
            self.idleWakeTask = nil
            signal.wrappedValue = ticket.id
        }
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
