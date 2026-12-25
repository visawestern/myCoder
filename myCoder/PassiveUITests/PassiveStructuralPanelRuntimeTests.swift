import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Pure panel-local cancellation and ownership regression. The actual native
/// clip and ScrollView preference order require the separate AppKit test.
@MainActor
@Suite("Passive structural panel publication lifecycle")
struct PassiveStructuralPanelRuntimeTests {
    private typealias Runtime = PassiveStructuralPanelRuntime
    private typealias Window = PassiveChatPresentationWindow

    private func makeScope(sceneID: UUID = UUID(), hydrationID: UUID = UUID()) -> Runtime.Scope {
        .init(owner: .init(windowID: sceneID, chatID: "synthetic-chat", displayGeneration: UUID()),
              projectRoot: "/synthetic/project", hydrationVisitID: hydrationID)
    }

    private func makeWindow(scope: Runtime.Scope) -> Window {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        let raw = (0..<12).flatMap { index in
            [Message(id: "u\(index)", role: .user, content: "question", isFinished: true,
                     timestamp: epoch.addingTimeInterval(Double(index * 2))),
             Message(id: "a\(index)", role: .assistant, content: "answer", isFinished: true,
                     timestamp: epoch.addingTimeInterval(Double(index * 2 + 1)))]
        }
        let feed = ChatFeedRenderLogic.snapshot(from: raw)
        let ids = feed.messages.map(\.id)
        return Window(canonical: feed, evidence: .init(owner: scope.owner, canonicalDisplayIDs: ids,
            retainedDisplayIDs: Array(ids.dropFirst(4)), protectedDisplayIDs: [],
            exactStoredSuffixConfirmed: true, confirmedBottom: true, searchingOrSeeking: false))
    }

    @Test("User motion and source publication cancel provisional hide and delayed navigation")
    func provisionalCancellation() throws {
        let runtime = Runtime()
        let scope = makeScope()
        runtime.enter(scope)
        let window = makeWindow(scope: scope)
        #expect(window.hiddenPrefixCount == 4)
        let stamp = Runtime.Stamp(owner: scope.owner, revision: window.revision,
                                  layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        runtime.window = window
        runtime.provisionalInitialTrim = stamp
        runtime.expectCorrection(stamp)
        runtime.validatedCorrectionPublication = stamp
        runtime.initiallyHiddenRawIDs = ["u0", "a0", "u1", "a1"]
        runtime.installedSourceRevision = runtime.sourceRevision
        let ticket = try #require(window.navigationTicket(targetID: "u11"))
        let previousInteraction = runtime.interactionID
        runtime.pendingNavigation = .init(authority: .init(ticket: ticket, interactionID: previousInteraction),
                                          intent: .navigator)
        runtime.noteInteraction()
        #expect(runtime.window == nil)
        #expect(runtime.provisionalInitialTrim == nil)
        #expect(runtime.expectedCorrection == nil)
        #expect(runtime.validatedCorrectionPublication == nil)
        #expect(runtime.initiallyHiddenRawIDs.isEmpty)
        #expect(runtime.installedSourceRevision == nil)
        #expect(runtime.pendingNavigation == nil)
        #expect(runtime.interactionID != previousInteraction)
        #expect(runtime.interacted)

        // Independently exercise same-ID canonical/protection source
        // invalidation before the provisional trim can publish.
        runtime.window = window
        runtime.provisionalInitialTrim = stamp
        runtime.expectCorrection(stamp)
        runtime.validatedCorrectionPublication = stamp
        runtime.installedSourceRevision = runtime.sourceRevision
        let previousSource = runtime.sourceRevision
        runtime.sourceChanged()
        #expect(runtime.window == nil)
        #expect(runtime.provisionalInitialTrim == nil)
        #expect(runtime.expectedCorrection == nil)
        #expect(runtime.validatedCorrectionPublication == nil)
        #expect(runtime.sourceRevision != previousSource)
        #expect(runtime.installedSourceRevision == nil)
    }

    @Test("Canceled ordinary reveal fails open without retaining an installed projection")
    func ordinaryRevealCancellation() {
        let runtime = Runtime()
        let scope = makeScope()
        runtime.enter(scope)
        let window = makeWindow(scope: scope)
        runtime.window = window
        let stamp = Runtime.Stamp(owner: scope.owner, revision: window.revision,
                                  layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        runtime.expectCorrection(stamp)
        runtime.validatedCorrectionPublication = stamp
        runtime.installedSourceRevision = runtime.sourceRevision
        runtime.initiallyHiddenRawIDs = ["u0", "a0"]
        runtime.desired = .init(stamp: stamp, ids: window.presentedIDs)
        runtime.published = runtime.desired
        runtime.frameSubmissionID = UUID()
        // A real interaction during an ordinary reveal cannot leave an
        // unacknowledged partial projection or stale native publication.
        runtime.noteInteraction()
        #expect(runtime.window == nil)
        #expect(runtime.expectedCorrection == nil)
        #expect(runtime.validatedCorrectionPublication == nil)
        #expect(runtime.provisionalInitialTrim == nil)
        #expect(runtime.desired == nil)
        #expect(runtime.published == nil)
        #expect(runtime.frameSubmissionID == nil)
    }

    @Test("Canceled unpublished ordinary prepend retains its actual acknowledged presentation")
    func canceledBeforeOrdinaryPublication() throws {
        let runtime = Runtime()
        let scope = makeScope()
        runtime.enter(scope)
        let accepted = makeWindow(scope: scope)
        let oldStamp = Runtime.Stamp(owner: scope.owner, revision: accepted.revision,
                                     layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        runtime.window = accepted
        runtime.installedSourceRevision = runtime.sourceRevision
        let oldPublication = Runtime.Publication(stamp: oldStamp, ids: accepted.presentedIDs)
        runtime.published = oldPublication
        runtime.desired = oldPublication
        var candidate = accepted
        let plan = try #require(candidate.planOlderTurns(owner: scope.owner, revision: accepted.revision,
                                                          preserving: "u2"))
        let didCommit = candidate.commit(plan)
        #expect(didCommit)
        #expect(candidate.presentedIDs.count > accepted.presentedIDs.count)
        let newStamp = Runtime.Stamp(owner: scope.owner, revision: candidate.revision,
                                     layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        runtime.window = candidate
        runtime.expectCorrection(newStamp, previousWindow: accepted)
        runtime.noteInteraction()
        #expect(runtime.window?.revision == accepted.revision)
        #expect(runtime.window?.presentedIDs == accepted.presentedIDs)
        #expect(runtime.expectedCorrection == nil)
        #expect(runtime.previousAcknowledgedWindow == nil)
        #expect(runtime.published == oldPublication)
        #expect(runtime.desired == oldPublication)
    }

    @Test("Same hydration visit remount has fresh display owner; stale disappearance cannot clear it")
    func mountOwnership() {
        let runtime = Runtime()
        let sceneID = UUID(), hydrationID = UUID()
        let old = makeScope(sceneID: sceneID, hydrationID: hydrationID)
        let new = makeScope(sceneID: sceneID, hydrationID: hydrationID)
        #expect(old.hydrationVisitID == new.hydrationVisitID)
        #expect(old.owner.displayGeneration != new.owner.displayGeneration)
        runtime.enter(old)
        runtime.window = makeWindow(scope: old)
        runtime.disappear(expectedOwner: old.owner)
        #expect(runtime.scope == nil)
        #expect(runtime.window == nil)
        runtime.enter(new)
        runtime.window = makeWindow(scope: new)
        runtime.disappear(expectedOwner: old.owner)
        #expect(runtime.scope == new)
        #expect(runtime.window?.owner == new.owner)
        runtime.disappear(expectedOwner: new.owner)
        #expect(runtime.scope == nil)
        #expect(runtime.window == nil)
    }
}
