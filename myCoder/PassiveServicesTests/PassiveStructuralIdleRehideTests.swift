import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Exact idle re-hide from stored structural history")
struct PassiveStructuralIdleRehideTests {
    private typealias Window = PassiveChatPresentationWindow
    private typealias Deadline = PassiveStructuralIdleDeadline
    private let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "synthetic-idle", displayGeneration: UUID())
    private let root = "/synthetic/idle"

    @Test("Real stored span stays unchanged at 299 and 300 seconds; unobserved or protected group cannot hide")
    func storedIdleRehide() throws {
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        try database.insertProject(id: "synthetic", name: "Synthetic", path: root)
        try database.insertSession(id: owner.chatID, projectId: "synthetic", title: "Synthetic", directory: "")
        var raw: [Message] = []
        for i in 0..<13 {
            let group = [
                Message(id: "u\(i)", role: .user, content: "Question \(i)", isFinished: true),
                Message(id: "t\(i)", role: .assistant, content: "", reasoning: "Thinking \(i)", isFinished: true),
                Message(id: "a\(i)", role: .assistant, content: "Error \(i)", isFinished: i != 2)
            ]
            for row in group {
                try database.insertMessage(id: row.id, sessionId: owner.chatID,
                                           role: row.role == .user ? "user" : "assistant", content: row.content,
                                           reasoning: row.reasoning.isEmpty ? nil : row.reasoning,
                                           isFinished: row.isFinished)
            }
            raw.append(contentsOf: group)
        }
        let savedBefore = try database.getMessagesBySession(sessionId: owner.chatID)
        let displayed = ChatFeedRenderLogic.snapshot(from: raw)
        let canonical = displayed.messages.map(\.id)
        let sourceRevision = UUID()
        let firstSpan = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: owner.chatID, userAnchorCount: 13))
        let initial = try evidence(firstSpan, raw: raw, displayed: displayed, revision: sourceRevision, protected: [])
        let baseline = initial.receipt.hiddenDisplayedIDs
        #expect(baseline == ["u0", "a0", "u1", "a1", "u2", "a2"])
        var window = Window(canonical: displayed, evidence: initial.evidence)
        guard case .reveal(let plan) = window.planExplicitTarget("u0", owner: owner, revision: window.revision) else {
            Issue.record("Old resident structural group must be revealed")
            return
        }
        let didReveal = window.commit(plan)
        #expect(didReveal)
        #expect(window.presentedIDs == canonical)
        let eligible = try #require(window.earlierRevealedGroupAnchors(baselineHiddenIDs: baseline))
        #expect(eligible == ["u0", "u1", "u2"])
        let observed = try #require(window.visibleEarlierGroupAnchors(
            baselineHiddenIDs: baseline, actualVisibleIDs: ["a0", "u2"]))
        #expect(observed == ["u0", "u2"])
        #expect(window.visibleEarlierGroupAnchors(baselineHiddenIDs: baseline, actualVisibleIDs: ["foreign"]) == nil)
        var deadline = Deadline()
        let visit = Deadline.Visit(owner: owner, projectRoot: root, sourceRevision: sourceRevision,
                                   attachmentID: UUID())
        let pub = Deadline.Publication(visit: visit, presentationRevision: window.revision,
                                       interactionID: UUID(), presentedIDs: window.presentedIDs)
        deadline.noteEncounter(visit: visit, observedGroupIDs: observed)
        let start = ContinuousClock().now
        let pending = deadline.beginIdle(publication: pub, eligibleGroupIDs: eligible,
                                         isAtPhysicalBottom: true, now: start)
        let ticket = try #require(pending)
        let early = deadline.take(ticket: ticket, publication: pub, eligibleGroupIDs: eligible,
                                  isAtPhysicalBottom: true, now: start.advanced(by: .seconds(299)))
        #expect(early == nil)
        #expect(window.presentedIDs == canonical)
        let atDeadline = deadline.take(ticket: ticket, publication: pub, eligibleGroupIDs: eligible,
                                       isAtPhysicalBottom: true, now: start.advanced(by: .seconds(300)))
        let authorized = try #require(atDeadline)
        #expect(authorized == ["u0", "u2"])
        #expect(deadline.isClaimCurrent(ticket: ticket, publication: pub, eligibleGroupIDs: eligible,
                                        isAtPhysicalBottom: true))
        let freshSpan = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: owner.chatID, userAnchorCount: 13))
        let fresh = try evidence(freshSpan, raw: raw, displayed: displayed, revision: sourceRevision, protected: [])
        let rehidden = try #require(window.idleRehideCandidate(canonical: displayed, evidence: fresh.evidence,
                                                              baselineHiddenIDs: baseline,
                                                              authorizedGroupIDs: authorized))
        #expect(rehidden.hiddenPrefixCount == 2)
        #expect(rehidden.presentedIDs == Array(canonical.dropFirst(2)))
        #expect(rehidden.presentedIDs.contains("u1"))
        #expect(rehidden.presentedIDs.contains("u2"))
        #expect(window.reconciled(canonical: displayed, evidence: fresh.evidence).hiddenPrefixCount == 0)
        #expect(window.idleRehideCandidate(canonical: displayed, evidence: fresh.evidence,
                                           baselineHiddenIDs: baseline, authorizedGroupIDs: ["u2"]) == nil)
        #expect(window.idleRehideCandidate(canonical: displayed, evidence: fresh.evidence,
                                           baselineHiddenIDs: baseline, authorizedGroupIDs: ["u0", "foreign"]) == nil)
        let protected = try evidence(freshSpan, raw: raw, displayed: displayed, revision: sourceRevision,
                                     protected: ["t0"])
        #expect(protected.receipt.hiddenDisplayedIDs.isEmpty)
        #expect(window.idleRehideCandidate(canonical: displayed, evidence: protected.evidence,
                                           baselineHiddenIDs: baseline, authorizedGroupIDs: authorized) == nil)
        deadline.cancelIdle()
        #expect(!deadline.isClaimCurrent(ticket: ticket, publication: pub, eligibleGroupIDs: eligible,
                                         isAtPhysicalBottom: true))

        let savedAfter = try database.getMessagesBySession(sessionId: owner.chatID)
        #expect(savedAfter.map(\.id) == savedBefore.map(\.id))
        #expect(savedAfter.map(\.content) == savedBefore.map(\.content))
        #expect(savedAfter.map(\.reasoning) == savedBefore.map(\.reasoning))
        #expect(savedAfter.map(\.isFinished) == savedBefore.map(\.isFinished))
        #expect(raw.map(\.id) == freshSpan.rows.map(\.position.id))
        #expect(ChatFeedRenderLogic.snapshot(from: raw).messages.map(\.id) == canonical)
    }

    private func evidence(_ span: LocalDisplayHistorySpan, raw: [Message], displayed: ChatFeedSnapshot,
                          revision: UUID, protected: Set<String>) throws
        -> (receipt: PassiveStructuralSpanReceipt.Receipt, evidence: Window.Evidence) {
        let capture = try #require(PassiveStructuralSpanReceipt.capture(
            raw: raw, displayed: displayed, owner: owner, projectRoot: root,
            revision: revision, protectedIDs: protected))
        let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
            span: span, requested: capture, current: capture))
        let evidence = try #require(Window.Evidence.validated(
            receipt: receipt, canonical: displayed, owner: owner, projectRoot: root,
            sourceRevision: revision, protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false))
        return (receipt, evidence)
    }
}
