import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 4.3: событие движка → переход машины состояний.
@Suite("События движка → фаза хода (книга 4.3)")
struct DirectTurnPhaseLogicTests {

    @Test("Текст и reasoning отмечают байт в streaming")
    func textAndReasoningNoteByte() {
        var machine = TurnPhaseMachine(phase: .requesting)
        let now = Date(timeIntervalSince1970: 1_000)
        DirectTurnPhaseLogic.apply(&machine, event: .text("hi"), now: now)
        #expect(machine.phase == .streaming(lastByteAt: now))
        let later = now.addingTimeInterval(5)
        DirectTurnPhaseLogic.apply(&machine, event: .reasoning("hm"), now: later)
        #expect(machine.phase == .streaming(lastByteAt: later))
    }

    @Test("Старт инструмента ведёт к исполнению, финал закрывает ход")
    func toolAndFinish() {
        var machine = TurnPhaseMachine(phase: .requesting)
        DirectTurnPhaseLogic.apply(
            &machine,
            event: .toolStarted(tool: "read_file", arguments: [:], callID: "c"))
        #expect(machine.phase == .executingTool(tool: "read_file"))
        DirectTurnPhaseLogic.apply(&machine, event: .finished(finishReason: "stop"))
        #expect(machine.phase == .finished)
    }

    @Test("Недопустимый переход отбрасывается, фаза не ломается")
    func invalidTransitionIgnored() {
        var machine = TurnPhaseMachine(phase: .idle)
        DirectTurnPhaseLogic.apply(&machine, event: .finished(finishReason: "stop"))
        #expect(machine.phase == .idle, "из idle в finished без хода нельзя")
    }

    @Test("После результата инструмента фаза снова «запрос», а не «выполняется»")
    func toolFinishedReturnsToRequesting() {
        var machine = TurnPhaseMachine(phase: .executingTool(tool: "grep"))
        DirectTurnPhaseLogic.apply(
            &machine,
            event: .toolFinished(tool: "grep", callID: "c", result: "ok"))
        #expect(machine.phase == .requesting)
    }

    @Test("Служебные события фазу не меняют")
    func serviceEventsDoNotMove() {
        var machine = TurnPhaseMachine(phase: .streaming(lastByteAt: nil))
        DirectTurnPhaseLogic.apply(&machine, event: .notice("retry"))
        DirectTurnPhaseLogic.apply(&machine, event: .console("log"))
        DirectTurnPhaseLogic.apply(&machine, event: .rawEvents(["{}"]))
        #expect(machine.phase == .streaming(lastByteAt: nil))
    }
}
