import Testing
import Foundation
import Observation
import Synchronization
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Центр фазы хода")
struct TurnPhaseCenterTests {
    @Test("The live owner projects active phases, accepts only valid transitions and never revives a retired receipt")
    func projectsUserVisibleActivity() throws {
        let moment = Date(timeIntervalSince1970: 42)
        let all: [TurnPhase] = [
            .idle, .preparing, .requesting, .streaming(lastByteAt: moment),
            .awaitingApproval(tool: "question"), .executingTool(tool: "read_file"),
            .retrying(attempt: 2, at: moment), .finished, .failed(reason: "offline"), .cancelled,
        ]
        var acceptedPairs = 0
        for from in all {
            for to in all {
                // The machine table has its own exhaustive test. Verify the
                // separate ownership rule and observation at the public center.
                let center = TurnPhaseCenter()
                let own = center.begin(sessionID: "a", assistantID: "same-row")
                let sibling = center.begin(sessionID: "b", assistantID: "same-row")
                try #require(center.receive(.requestStarted, for: sibling))
                try prepare(from, for: own, in: center)
                let before: TurnPhase? = from == .idle ? nil : from
                try #require(center.phase(for: "a") == before)
                let ownChanges = observePhase(in: center, sessionID: "a")
                let siblingChanges = observePhase(in: center, sessionID: "b")
                let activityChanges = Mutex(0)
                withObservationTracking {
                    _ = center.activeSessionIDs
                    _ = center.hasActiveTurn
                } onChange: {
                    activityChanges.withLock { $0 += 1 }
                }

                let shouldAccept = from.isActive && TurnPhaseMachine.canMove(from: from, to: to)
                let accepted = center.move(to: to, for: own)
                let expected = shouldAccept ? to : before
                let active = expected?.isActive == true
                let pair = "\(from) → \(to)"
                #expect(accepted == shouldAccept, "\(pair)")
                #expect(center.phase(for: "a") == expected, "\(pair)")
                #expect(center.label(for: "a") == expected?.label, "\(pair)")
                #expect(center.activeSessionIDs == (active ? ["a", "b"] : ["b"]), "\(pair)")
                #expect(ownChanges.count.withLock { $0 } == (before == expected ? 0 : 1), "\(pair)")
                #expect(activityChanges.withLock { $0 } == (from.isActive == active ? 0 : 1), "\(pair)")
                #expect(siblingChanges.count.withLock { $0 } == 0, "\(pair)")
                #expect(center.turn(for: "b") == sibling && center.phase(for: "b") == .requesting, "\(pair)")
                center.remove(sessionID: "b")
                #expect(center.hasActiveTurn == active, "\(pair)")
                if accepted { acceptedPairs += 1 }
            }
        }
        #expect(acceptedPairs == 39)
    }

    // Use real center inputs to reach every available source phase. The
    // effective idle case uses a removed receipt, not an invented live turn.
    private func prepare(_ phase: TurnPhase, for turn: TurnPhaseCenter.Turn,
                         in center: TurnPhaseCenter) throws {
        switch phase {
        case .idle:
            center.remove(sessionID: "a")
        case .preparing:
            break
        default:
            try #require(center.receive(.requestStarted, for: turn))
            switch phase {
            case .requesting: break
            case .streaming(let moment):
                let byteAt = try #require(moment)
                try #require(center.receive(.text("fixture"), for: turn, now: byteAt))
            case .retrying(let attempt, let at):
                try #require(center.receive(.retryWaiting(attempt: attempt, until: at), for: turn))
            case .executingTool(let name):
                try #require(center.receive(.toolStarted(tool: name, arguments: [:], callID: "fixture"), for: turn))
            case .finished:
                try #require(center.receive(.finished(finishReason: "stop"), for: turn))
            default:
                try #require(center.move(to: phase, for: turn))
            }
        }
    }

    @Test("Поздние текст, ошибка и финал не меняют текущую попытку с тем же id")
    func oldAttemptCannotReanimate() {
        let center = TurnPhaseCenter()
        let old = center.begin(sessionID: "a", assistantID: "message")
        #expect(center.move(to: .requesting, for: old))
        #expect(center.receive(.text("stored"), for: old))
        #expect(center.move(to: .cancelled, for: old))
        #expect(!center.receive(.text("late"), for: old))
        #expect(!center.move(to: .failed(reason: "late"), for: old))
        #expect(center.phase(for: "a") == .cancelled)
        let next = center.begin(sessionID: "a", assistantID: "message")
        #expect(next != old)
        #expect(center.move(to: .requesting, for: next))
        #expect(!center.receive(.finished(finishReason: "late"), for: old))
        #expect(!center.receive(.text("late"), for: old))
        #expect(center.phase(for: "a") == .requesting)
        #expect(center.receive(.text("fresh"), for: next))
    }

    @Test("Ошибка одной сессии не завершает другую; повторный финал не затирает ошибку")
    func sessionsAreIndependent() {
        let center = TurnPhaseCenter()
        let a = center.begin(sessionID: "a", assistantID: "same")
        let b = center.begin(sessionID: "b", assistantID: "same")
        #expect(center.move(to: .requesting, for: a))
        #expect(center.move(to: .requesting, for: b))
        #expect(center.move(to: .failed(reason: "offline"), for: a))
        #expect(!center.move(to: .finished, for: a))
        #expect(center.phase(for: "a") == .failed(reason: "offline"))
        #expect(center.phase(for: "b") == .requesting)
        #expect(center.activeSessionIDs == ["b"])
        #expect(center.label(for: "unknown") == nil)
        center.reset()
        #expect(!center.hasActiveTurn && center.activeSessionIDs.isEmpty)
        #expect(!center.receive(.text("after reset"), for: b))
    }

    @Test("Порция текста не перерисовывает глобальный индикатор и боковую панель")
    func bytesDoNotInvalidateActivityProjection() {
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "a", assistantID: "message")
        #expect(center.move(to: .requesting, for: turn))
        let changed = Mutex(0)
        withObservationTracking {
            _ = center.hasActiveTurn
            _ = center.activeSessionIDs
        } onChange: {
            changed.withLock { $0 += 1 }
        }
        #expect(center.receive(.text("first"), for: turn))
        #expect(center.receive(.text("second"), for: turn))
        #expect(changed.withLock { $0 } == 0)
        #expect(center.move(to: .cancelled, for: turn))
        #expect(changed.withLock { $0 } == 1)
    }

    @Test("Байты другого чата не обновляют наблюдателей его соседей")
    func streamBytesInvalidateOnlyTheirPhase() {
        let center = TurnPhaseCenter()
        let a = center.begin(sessionID: "a", assistantID: "same")
        let b = center.begin(sessionID: "b", assistantID: "same")
        #expect(center.move(to: .requesting, for: a))
        #expect(center.move(to: .requesting, for: b))
        let aChanges = Mutex(0)
        let bChanges = Mutex(0)
        withObservationTracking {
            _ = center.phase(for: "a")
            _ = center.label(for: "a")
        } onChange: {
            aChanges.withLock { $0 += 1 }
        }
        withObservationTracking {
            _ = center.phase(for: "b")
        } onChange: {
            bChanges.withLock { $0 += 1 }
        }

        let date = Date(timeIntervalSince1970: 42)
        #expect(center.receive(.text("b1"), for: b, now: date))
        #expect(center.receive(.text("b2"), for: b, now: date.addingTimeInterval(1)))
        #expect(center.phase(for: "b") == .streaming(lastByteAt: date.addingTimeInterval(1)))
        #expect(bChanges.withLock { $0 } == 1)
        #expect(aChanges.withLock { $0 } == 0)
        #expect(center.phase(for: "a") == .requesting)
        #expect(center.receive(.text("a1"), for: a, now: date))
        #expect(aChanges.withLock { $0 } == 1)
    }

    @Test("Подписчик видит появление, замену, удаление и сброс своей фазы")
    func phaseObserversFollowScopeLifecycle() {
        let center = TurnPhaseCenter()
        let added = observePhase(in: center, sessionID: "a")
        let initial = center.begin(sessionID: "a", assistantID: "same")
        #expect(added.count.withLock { $0 } == 1)

        let replaced = observePhase(in: center, sessionID: "a")
        let replacement = center.begin(sessionID: "a", assistantID: "same")
        #expect(replaced.count.withLock { $0 } == 1)
        #expect(!center.receive(.text("late"), for: initial))

        let b = center.begin(sessionID: "b", assistantID: "same")
        let bChanges = observePhase(in: center, sessionID: "b")
        let removed = observePhase(in: center, sessionID: "a")
        center.remove(sessionID: "a")
        #expect(removed.count.withLock { $0 } == 1)
        #expect(bChanges.count.withLock { $0 } == 0)
        #expect(center.phase(for: "a") == nil)
        #expect(!center.receive(.text("late"), for: replacement))

        let readded = observePhase(in: center, sessionID: "a")
        let fresh = center.begin(sessionID: "a", assistantID: "same")
        #expect(readded.count.withLock { $0 } == 1)
        let reset = observePhase(in: center, sessionID: "a")
        center.reset()
        #expect(reset.count.withLock { $0 } == 1)
        #expect(bChanges.count.withLock { $0 } == 1)
        #expect(center.phase(for: "a") == nil && center.phase(for: "b") == nil)
        #expect(!center.receive(.text("late"), for: fresh))
        #expect(!center.receive(.text("late"), for: b))
    }

    private func observePhase(in center: TurnPhaseCenter, sessionID: String) -> PhaseChanges {
        let changes = PhaseChanges()
        withObservationTracking {
            _ = center.phase(for: sessionID)
        } onChange: {
            changes.count.withLock { $0 += 1 }
        }
        return changes
    }

    @Test("Ожидание вопроса, отказ без запуска, повтор и остановка")
    func approvalAndRetry() {
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: nil, assistantID: "question")
        #expect(center.move(to: .requesting, for: turn))
        #expect(center.move(to: .awaitingApproval(tool: "question"), for: turn))
        #expect(center.hasActiveTurn && center.activeSessionIDs.isEmpty)
        #expect(center.label(for: nil)?.contains("question") == true)
        #expect(center.receive(.toolFinished(tool: "question", callID: "pending", result: "not run"), for: turn))
        #expect(center.phase(for: nil) == .requesting)
        let next = Date(timeIntervalSince1970: 600)
        #expect(center.receive(.retryWaiting(attempt: 2, until: next), for: turn))
        #expect(center.phase(for: nil) == .retrying(attempt: 2, at: next))
        #expect(center.receive(.requestStarted, for: turn))
        #expect(center.phase(for: nil) == .requesting)
        #expect(center.receive(.retryWaiting(attempt: nil, until: next), for: turn))
        #expect(center.move(to: .cancelled, for: turn))
        #expect(!center.receive(.requestStarted, for: turn))
        #expect(center.phase(for: nil) == .cancelled && !center.hasActiveTurn)
    }
}

private final class PhaseChanges: Sendable {
    let count = Mutex(0)
}
