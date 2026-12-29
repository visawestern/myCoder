import Foundation
import Observation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Retry controls belong to one turn and chat visit")
struct TurnRetryOwnershipTests {
    @Test("Two simultaneous chat waits cannot consume a sibling or stale A to B to A click")
    func chatVisitOwnership() throws {
        let center = TurnPhaseCenter()
        let turnA = center.begin(sessionID: "a", assistantID: "same-row")
        let turnB = center.begin(sessionID: "b", assistantID: "same-row")
        let signalA = try #require(center.retrySignal(for: turnA))
        let signalB = try #require(center.retrySignal(for: turnB))
        #expect(signalA !== signalB)
        signalA.setWaiting(true)
        signalB.setWaiting(true)
        defer {
            signalA.setWaiting(false)
            signalB.setWaiting(false)
        }

        let visitA1 = UUID()
        let visitB = UUID()
        let renderedA1 = try #require(center.retryPresentation(for: "a", visitID: visitA1))
        let renderedB = try #require(center.retryPresentation(for: "b", visitID: visitB))
        let ticketA = try #require(renderedA1.signal.requestableWaitID)
        let ticketB = try #require(renderedB.signal.requestableWaitID)
        #expect(!center.requestRetry(renderedA1, waitID: ticketA,
                                     visibleSessionID: "b", visibleVisitID: visitB))
        #expect(!center.requestRetry(renderedB, waitID: ticketA,
                                     visibleSessionID: "b", visibleVisitID: visitB))
        #expect(!signalA.consume() && !signalB.consume())

        let visitA2 = UUID()
        #expect(!center.requestRetry(renderedA1, waitID: ticketA,
                                     visibleSessionID: "a", visibleVisitID: visitA2))
        let renderedA2 = try #require(center.retryPresentation(for: "a", visitID: visitA2))
        #expect(center.requestRetry(renderedA2, waitID: ticketA,
                                    visibleSessionID: "a", visibleVisitID: visitA2))
        #expect(!signalB.consume())
        #expect(signalA.consume())
        #expect(!center.requestRetry(renderedA2, waitID: ticketA,
                                     visibleSessionID: "a", visibleVisitID: visitA2))
        #expect(!signalA.consume())
        #expect(center.requestRetry(renderedB, waitID: ticketB,
                                    visibleSessionID: "b", visibleVisitID: visitB))
        #expect(signalB.consume())
    }

    @Test("Reused assistant row gets a different retry signal; retired and cancelled receipts deny clicks")
    func sameRowSuccessorAndCancel() throws {
        let center = TurnPhaseCenter()
        let retired = center.begin(sessionID: "a", assistantID: "same-row")
        let visit = UUID()
        let prior = try #require(center.retryPresentation(for: "a", visitID: visit))
        prior.signal.setWaiting(true)
        defer { prior.signal.setWaiting(false) }
        let priorTicket = try #require(prior.signal.requestableWaitID)
        let changes = Mutex(0)
        withObservationTracking {
            _ = center.retryPresentation(for: "a", visitID: visit)
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        let current = center.begin(sessionID: "a", assistantID: "same-row", continuing: retired)
        #expect(changes.withLock { $0 } == 1)
        let fresh = try #require(center.retryPresentation(for: "a", visitID: visit))
        #expect(center.retrySignal(for: retired) == nil)
        #expect(prior.signal !== fresh.signal)
        fresh.signal.setWaiting(true)
        defer { fresh.signal.setWaiting(false) }
        let freshTicket = try #require(fresh.signal.requestableWaitID)
        #expect(!center.requestRetry(prior, waitID: priorTicket,
                                     visibleSessionID: "a", visibleVisitID: visit))
        #expect(!prior.signal.consume() && !fresh.signal.consume())
        #expect(center.move(to: .cancelled, for: current))
        #expect(center.retryPresentation(for: "a", visitID: visit) == nil)
        #expect(!center.requestRetry(fresh, waitID: freshTicket,
                                     visibleSessionID: "a", visibleVisitID: visit))
        #expect(!fresh.signal.consume())
        #expect(center.retryPresentation(for: nil, visitID: visit) == nil)
    }
}
