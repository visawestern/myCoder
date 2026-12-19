import Testing
import Foundation
import Observation
import Synchronization
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Центр фазы хода")
struct TurnPhaseCenterTests {
    @Test("Подготовка, запрос, поток и финал — из одной фазы")
    func projectsUserVisibleActivity() {
        let center = TurnPhaseCenter()
        let moment = Date(timeIntervalSince1970: 42)
        let turn = center.begin(sessionID: "a", assistantID: "message")
        #expect(center.phase(for: "a") == .preparing)
        #expect(center.hasActiveTurn)
        #expect(center.activeSessionIDs == ["a"])
        #expect(center.move(to: .requesting, for: turn))
        #expect(center.receive(.text("first"), for: turn, now: moment))
        #expect(center.phase(for: "a") == .streaming(lastByteAt: moment))
        #expect(center.label(for: "a") == TurnPhase.streaming(lastByteAt: moment).label)
        #expect(center.receive(.finished(finishReason: "stop"), for: turn))
        #expect(center.phase(for: "a") == .finished)
        #expect(center.label(for: "a") == nil)
        #expect(!center.hasActiveTurn && center.activeSessionIDs.isEmpty)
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
