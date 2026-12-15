import Foundation
import Testing
@testable import MyCoderCore

/// The ExpectedTask lifecycle: a directive may only move through the
/// explicit table, and a terminal task is never resurrected.
@Suite("ExpectedTask status transitions")
struct ExpectedTaskStatusLogicTests {

    private func task(_ status: ExpectedTask.Status) -> ExpectedTask {
        ExpectedTask(sessionID: "s1", text: "Do it", status: status)
    }

    @Test("every legal edge is accepted")
    func legalEdges() {
        let edges: [(ExpectedTask.Status, ExpectedTask.Status)] = [
            (.pending, .assessing), (.pending, .queuedInline), (.pending, .cancelled),
            (.assessing, .runningParallel), (.assessing, .deferred),
            (.assessing, .queuedInline), (.assessing, .cancelled),
            (.runningParallel, .verifying), (.runningParallel, .failed),
            (.runningParallel, .cancelled),
            (.verifying, .done), (.verifying, .failed), (.verifying, .cancelled),
            (.deferred, .assessing), (.deferred, .queuedInline), (.deferred, .cancelled),
            (.queuedInline, .done), (.queuedInline, .failed), (.queuedInline, .cancelled),
            (.interrupted, .assessing), (.interrupted, .cancelled),
        ]
        for (from, to) in edges {
            #expect(ExpectedTaskStatusLogic.canTransition(from: from, to: to),
                    "expected \(from) → \(to) to be legal")
        }
    }

    @Test("terminal statuses never leave themselves")
    func terminalIsSticky() {
        for status in ExpectedTaskStatusLogic.terminal {
            #expect(ExpectedTaskStatusLogic.isTerminal(status))
            for target in ExpectedTask.Status.allCases {
                #expect(!ExpectedTaskStatusLogic.canTransition(from: status, to: target))
            }
        }
    }

    @Test("a refused transition leaves the task untouched")
    func refusedTransitionDoesNotMutate() {
        var done = task(.done)
        let before = done.status
        #expect(!ExpectedTaskStatusLogic.transition(&done, to: .runningParallel))
        #expect(done.status == before)

        var pending = task(.pending)
        #expect(!ExpectedTaskStatusLogic.transition(&pending, to: .done))
        #expect(pending.status == .pending)
    }

    @Test("an accepted transition updates the status and finishes terminal tasks")
    func acceptedTransitionMutates() {
        var pending = task(.pending)
        #expect(ExpectedTaskStatusLogic.transition(&pending, to: .assessing))
        #expect(pending.status == .assessing)
        #expect(pending.finishedAt == nil)

        var verifying = task(.verifying)
        #expect(ExpectedTaskStatusLogic.transition(&verifying, to: .done))
        #expect(verifying.status == .done)
        #expect(verifying.finishedAt != nil)
    }
}
