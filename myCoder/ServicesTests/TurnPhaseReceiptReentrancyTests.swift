import Foundation
import Observation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Turn phase receipts still own their event after observation")
struct TurnPhaseReceiptReentrancyTests {
    enum Change: CaseIterable, Sendable {
        case cancel, replace, remove, reset
    }

    enum Delivery: CaseIterable, Sendable {
        case event, explicitMove
    }

    @Test("A live event must lose its receipt if observing it synchronously retires the turn",
          arguments: Change.allCases, Delivery.allCases)
    func invalidatedByObservation(change: Change, delivery: Delivery) throws {
        let center = TurnPhaseCenter()
        let chat = "fixture-chat"
        let initial = center.begin(sessionID: chat, assistantID: "same-row")
        try #require(center.move(to: .requesting, for: initial))
        if delivery == .explicitMove {
            try #require(center.move(to: .awaitingApproval(tool: "fixture question"), for: initial))
        }
        let notifications = Mutex(0)
        withObservationTracking {
            _ = center.phase(for: chat)
            _ = center.hasActiveTurn
        } onChange: {
            notifications.withLock { $0 += 1 }
            // Observation is delivered synchronously by the main-actor
            // phase mutation below, not via a Task/scheduling assumption.
            MainActor.assumeIsolated {
                switch change {
                case .cancel: center.move(to: .cancelled, for: initial)
                case .replace: _ = center.begin(sessionID: chat, assistantID: "same-row")
                case .remove: center.remove(sessionID: chat)
                case .reset: center.reset()
                }
            }
        }

        let accepted = delivery == .event
            ? center.receive(.text("stale payload"), for: initial, now: Date(timeIntervalSince1970: 42))
            : center.move(to: .requesting, for: initial)
        #expect(!accepted, "A retired event may not authorize writing to the assistant row")
        #expect(!center.isActive(initial))
        #expect(notifications.withLock { $0 } == 1)
        switch change {
        case .cancel:
            #expect(center.phase(for: chat) == .cancelled)
            #expect(center.activeSessionIDs.isEmpty)
        case .replace:
            #expect(center.phase(for: chat) == .preparing)
            #expect(center.turn(for: chat) != initial)
            #expect(center.activeSessionIDs == [chat])
        case .remove, .reset:
            #expect(center.phase(for: chat) == nil)
            #expect(center.activeSessionIDs.isEmpty)
        }
    }

    @Test("A genuine finish is accepted unless its diagnostic observer has installed a successor",
          arguments: [false, true], Delivery.allCases)
    func terminalReceipt(replaceInObserver: Bool, delivery: Delivery) throws {
        let center = TurnPhaseCenter()
        let chat = "fixture-chat"
        let initial = center.begin(sessionID: chat, assistantID: "same-row")
        try #require(center.move(to: .requesting, for: initial))
        try #require(center.observeTerminal(for: initial) { final in
            #expect(final == .finished)
            if replaceInObserver {
                _ = center.begin(sessionID: chat, assistantID: "same-row")
            }
        })
        let accepted = delivery == .event
            ? center.receive(.finished(finishReason: "stop"), for: initial)
            : center.move(to: .finished, for: initial)
        #expect(accepted == !replaceInObserver)
        #expect(center.phase(for: chat) == (replaceInObserver ? .preparing : .finished))
        #expect(center.activeSessionIDs == (replaceInObserver ? [chat] : []))
    }

    @Test("A successor retains its own terminal observer after the old finish returns")
    func successorKeepsOwnTerminalObserver() throws {
        let center = TurnPhaseCenter()
        let chat = "fixture-chat"
        let initial = center.begin(sessionID: chat, assistantID: "same-row")
        try #require(center.move(to: .requesting, for: initial))
        var observedInitial: [TurnPhase] = []
        var observedSuccessor: [TurnPhase] = []
        try #require(center.observeTerminal(for: initial) { phase in
            observedInitial.append(phase)
            let successor = center.begin(sessionID: chat, assistantID: "same-row")
            #expect(center.observeTerminal(for: successor) { observedSuccessor.append($0) })
        })

        #expect(!center.move(to: .finished, for: initial))
        #expect(observedInitial == [.finished])
        #expect(observedSuccessor.isEmpty)
        let successor = try #require(center.turn(for: chat))
        #expect(center.move(to: .requesting, for: successor))
        #expect(center.move(to: .cancelled, for: successor))
        #expect(!center.move(to: .finished, for: initial))
        #expect(observedInitial == [.finished])
        #expect(observedSuccessor == [.cancelled])
    }

    @Test("Observing another chat does not invalidate this event")
    func otherChatChangeKeepsReceipt() throws {
        let center = TurnPhaseCenter()
        let one = center.begin(sessionID: "one", assistantID: "same-row")
        let two = center.begin(sessionID: "two", assistantID: "same-row")
        try #require(center.move(to: .requesting, for: one))
        try #require(center.move(to: .requesting, for: two))
        withObservationTracking {
            _ = center.phase(for: "one")
        } onChange: {
            MainActor.assumeIsolated { _ = center.move(to: .cancelled, for: two) }
        }
        let time = Date(timeIntervalSince1970: 81)
        #expect(center.receive(.text("current"), for: one, now: time))
        #expect(center.phase(for: "one") == .streaming(lastByteAt: time))
        #expect(center.phase(for: "two") == .cancelled)
        #expect(center.activeSessionIDs == ["one"])
    }
    @Test("An accepted no-op phase move does not notify presentation")
    func samePhaseSilentlyAccepted() throws {
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "chat", assistantID: "assistant")
        try #require(center.move(to: .requesting, for: turn))
        let changes = Mutex(0)
        withObservationTracking {
            _ = center.phase(for: "chat")
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        #expect(center.move(to: .requesting, for: turn))
        #expect(changes.withLock { $0 } == 0)
        #expect(center.receive(.text("first"), for: turn))
        #expect(changes.withLock { $0 } == 1)
    }

}
