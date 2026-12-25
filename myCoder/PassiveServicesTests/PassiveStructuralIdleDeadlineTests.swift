import Foundation
import Testing
@testable import MyCoderServices

@Suite("Passive structural idle deadline")
struct PassiveStructuralIdleDeadlineTests {
    private typealias Deadline = PassiveStructuralIdleDeadline

    private func makeVisit(attachmentID: UUID = UUID(), sourceRevision: UUID = UUID()) -> Deadline.Visit {
        .init(owner: .init(windowID: UUID(), chatID: "synthetic-chat", displayGeneration: UUID()),
              projectRoot: "/synthetic/project", sourceRevision: sourceRevision, attachmentID: attachmentID)
    }

    private func publication(_ visit: Deadline.Visit, revision: UUID = UUID(), interaction: UUID = UUID(),
                             ids: [String] = ["u0", "a0", "u1", "a1", "tail"]) -> Deadline.Publication {
        .init(visit: visit, presentationRevision: revision, interactionID: interaction, presentedIDs: ids)
    }

    @Test("A real encountered group can claim once only at 300 seconds; identical bottom does not extend")
    func boundary() throws {
        var state = Deadline()
        let visit = makeVisit()
        let current = publication(visit)
        let start = ContinuousClock().now
        let actualMutation1 = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1"],
                                isAtPhysicalBottom: true, now: start)
        #expect(actualMutation1 == nil)
        state.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        let actualMutation2 = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1"],
                                                  isAtPhysicalBottom: true, now: start)
        let ticket = try #require(actualMutation2)
        #expect(ticket.groupIDs == ["u0"])
        #expect(ticket.due == start.advanced(by: .seconds(300)))
        let same = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1"],
                                   isAtPhysicalBottom: true, now: start.advanced(by: .seconds(150)))
        #expect(same == ticket)
        let actualMutation3 = state.take(ticket: ticket, publication: current, eligibleGroupIDs: ["u0", "u1"],
                           isAtPhysicalBottom: true, now: start.advanced(by: .seconds(299)))
        #expect(actualMutation3 == nil)
        let result = state.take(ticket: ticket, publication: current, eligibleGroupIDs: ["u0", "u1"],
                                isAtPhysicalBottom: true, now: ticket.due)
        #expect(result == ["u0"])
        let actualMutation4 = state.take(ticket: ticket, publication: current, eligibleGroupIDs: ["u0", "u1"],
                           isAtPhysicalBottom: true, now: ticket.due)
        #expect(actualMutation4 == nil)
        #expect(state.isClaimCurrent(ticket: ticket, publication: current, eligibleGroupIDs: ["u0", "u1"],
                                     isAtPhysicalBottom: true))
        let actualMutation5 = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1"],
                                isAtPhysicalBottom: true, now: ticket.due)
        #expect(actualMutation5 == nil)
    }

    @Test("A real reader movement restarts the full interval and stale wakes cannot consume a newer deadline")
    func interruption() throws {
        var state = Deadline()
        let visit = makeVisit()
        let first = publication(visit)
        let start = ContinuousClock().now
        state.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        let actualMutation6 = state.beginIdle(publication: first, eligibleGroupIDs: ["u0"],
                                               isAtPhysicalBottom: true, now: start)
        let old = try #require(actualMutation6)
        // Caller supplies false as soon as actual native geometry is one physical pixel above bottom.
        let actualMutation7 = state.beginIdle(publication: first, eligibleGroupIDs: ["u0"], isAtPhysicalBottom: false,
                                now: start.advanced(by: .seconds(299)))
        #expect(actualMutation7 == nil)
        let second = publication(visit, revision: first.presentationRevision)
        let returned = start.advanced(by: .seconds(310))
        let actualMutation8 = state.beginIdle(publication: second, eligibleGroupIDs: ["u0"],
                                                 isAtPhysicalBottom: true, now: returned)
        let fresh = try #require(actualMutation8)
        #expect(fresh.id != old.id)
        #expect(fresh.due == returned.advanced(by: .seconds(300)))
        let actualMutation9 = state.take(ticket: old, publication: second, eligibleGroupIDs: ["u0"],
                           isAtPhysicalBottom: true, now: fresh.due)
        #expect(actualMutation9 == nil)
        let actualMutation10 = state.take(ticket: fresh, publication: second, eligibleGroupIDs: ["u0"],
                           isAtPhysicalBottom: true, now: returned.advanced(by: .seconds(299)))
        #expect(actualMutation10 == nil)
        let actualMutation11 = state.take(ticket: fresh, publication: second, eligibleGroupIDs: ["u0"],
                           isAtPhysicalBottom: true, now: fresh.due)
        #expect(actualMutation11 == ["u0"])
        state.cancelIdle()
        #expect(!state.isClaimCurrent(ticket: fresh, publication: second, eligibleGroupIDs: ["u0"],
                                      isAtPhysicalBottom: true))
    }

    @Test("Current protection, membership and actual bottom fence an expired claim and its asynchronous result")
    func currentEligibility() throws {
        var state = Deadline()
        let visit = makeVisit()
        let current = publication(visit)
        let start = ContinuousClock().now
        state.noteEncounter(visit: visit, observedGroupIDs: ["u0", "u1", "missing"])
        let actualMutation12 = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1", "missing"],
                                                  isAtPhysicalBottom: true, now: start)
        let ticket = try #require(actualMutation12)
        #expect(ticket.groupIDs == ["u0", "u1"])
        let actualMutation13 = state.take(ticket: ticket, publication: current, eligibleGroupIDs: ["u1"],
                           isAtPhysicalBottom: true, now: ticket.due)
        #expect(actualMutation13 == nil)
        let actualMutation14 = state.beginIdle(publication: current, eligibleGroupIDs: ["u1"],
                                                 isAtPhysicalBottom: true, now: ticket.due)
        let fresh = try #require(actualMutation14)
        let actualMutation15 = state.take(ticket: fresh, publication: current, eligibleGroupIDs: ["u1"],
                           isAtPhysicalBottom: true, now: fresh.due)
        #expect(actualMutation15 == ["u1"])
        #expect(!state.isClaimCurrent(ticket: fresh, publication: current, eligibleGroupIDs: [],
                                      isAtPhysicalBottom: true))
        #expect(!state.isClaimCurrent(ticket: fresh, publication: current, eligibleGroupIDs: ["u1"],
                                      isAtPhysicalBottom: false))
        let changed = publication(visit, revision: current.presentationRevision,
                                  interaction: current.interactionID, ids: ["u1", "a1", "tail"])
        #expect(!state.isClaimCurrent(ticket: fresh, publication: changed, eligibleGroupIDs: ["u1"],
                                      isAtPhysicalBottom: true))
    }

    @Test("Remount, source change, foreign display and unknown geometry discard previous encounters")
    func scopeInvalidation() throws {
        let start = ContinuousClock().now
        let old = makeVisit()
        let oldPublication = publication(old)
        let remount = Deadline.Visit(owner: old.owner, projectRoot: old.projectRoot,
                                     sourceRevision: old.sourceRevision, attachmentID: UUID())
        let changedSource = Deadline.Visit(owner: old.owner, projectRoot: old.projectRoot,
                                           sourceRevision: UUID(), attachmentID: old.attachmentID)
        for next in [remount, changedSource, makeVisit()] {
            var state = Deadline()
            state.noteEncounter(visit: old, observedGroupIDs: ["u0"])
            let actualMutation16 = state.beginIdle(publication: oldPublication, eligibleGroupIDs: ["u0"],
                                                      isAtPhysicalBottom: true, now: start)
            let ticket = try #require(actualMutation16)
            let newPublication = publication(next)
            let actualMutation17 = state.beginIdle(publication: newPublication, eligibleGroupIDs: ["u0"],
                                    isAtPhysicalBottom: true, now: ticket.due)
            #expect(actualMutation17 == nil)
            let actualMutation18 = state.take(ticket: ticket, publication: newPublication, eligibleGroupIDs: ["u0"],
                               isAtPhysicalBottom: true, now: ticket.due)
            #expect(actualMutation18 == nil)
            state.noteEncounter(visit: next, observedGroupIDs: ["u1"])
            let actualMutation19 = state.beginIdle(publication: newPublication, eligibleGroupIDs: ["u0", "u1"],
                                                     isAtPhysicalBottom: true, now: ticket.due)
            let fresh = try #require(actualMutation19)
            #expect(fresh.groupIDs == ["u1"])
            state.invalidate()
            let actualMutation20 = state.take(ticket: fresh, publication: newPublication, eligibleGroupIDs: ["u1"],
                               isAtPhysicalBottom: true, now: fresh.due)
            #expect(actualMutation20 == nil)
            let actualMutation21 = state.beginIdle(publication: newPublication, eligibleGroupIDs: ["u1"],
                                    isAtPhysicalBottom: true, now: fresh.due)
            #expect(actualMutation21 == nil)
        }
    }

    @Test("Newly observed earlier group invalidates the previous pending or consumed ticket")
    func newEncounter() throws {
        var state = Deadline()
        let visit = makeVisit()
        let current = publication(visit)
        let now = ContinuousClock().now
        state.noteEncounter(visit: visit, observedGroupIDs: ["u0"])
        let actualMutation22 = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1"],
                                                 isAtPhysicalBottom: true, now: now)
        let first = try #require(actualMutation22)
        let actualMutation23 = state.take(ticket: first, publication: current, eligibleGroupIDs: ["u0", "u1"],
                           isAtPhysicalBottom: true, now: first.due)
        #expect(actualMutation23 == ["u0"])
        state.noteEncounter(visit: visit, observedGroupIDs: ["u1"])
        #expect(!state.isClaimCurrent(ticket: first, publication: current, eligibleGroupIDs: ["u0", "u1"],
                                      isAtPhysicalBottom: true))
        let actualMutation24 = state.beginIdle(publication: current, eligibleGroupIDs: ["u0", "u1"],
                                                  isAtPhysicalBottom: true, now: first.due)
        let second = try #require(actualMutation24)
        #expect(second.groupIDs == ["u0", "u1"])
        #expect(second.due == first.due.advanced(by: .seconds(300)))
    }
}
