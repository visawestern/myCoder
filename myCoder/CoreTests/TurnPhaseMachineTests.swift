import Testing
import Foundation
@testable import MyCoderCore

@Suite("Машина состояний хода (книга, п. 4.3)")
struct TurnPhaseMachineTests {

    @Test("Полная таблица всех типов фаз")
    func exhaustiveTable() {
        let date = Date(timeIntervalSince1970: 12)
        let phases: [TurnPhase] = [
            .idle, .preparing, .requesting, .streaming(lastByteAt: date),
            .awaitingApproval(tool: "x"), .executingTool(tool: "x"),
            .retrying(attempt: 2, at: date), .finished, .failed(reason: "x"), .cancelled
        ]
        let permitted: [Set<Int>] = [
            [0, 1], [2, 6, 8, 9], [2, 3, 4, 5, 6, 7, 8, 9], [2, 4, 5, 6, 7, 8, 9],
            [2, 4, 5, 6, 7, 8, 9], [2, 3, 4, 5, 6, 7, 8, 9], [2, 3, 6, 8, 9],
            [0, 1], [0, 1], [0, 1]
        ]
        for (from, phase) in phases.enumerated() {
            for (to, next) in phases.enumerated() {
                var machine = TurnPhaseMachine(phase: phase)
                let accepted = machine.move(to: next)
                #expect(accepted == permitted[from].contains(to), "\(phase) → \(next)")
                #expect(machine.phase == (accepted ? next : phase))
            }
        }
    }

    @Test("Нормальный ход: подготовка → запрос → стрим → инструмент → финал")
    func happyPath() {
        var machine = TurnPhaseMachine()
        // Мутирующий вызов нельзя класть внутрь #expect (макрос делает его
        // неизменяемым), поэтому переходы идут через функцию.
        func step(_ next: TurnPhase) -> Bool { machine.move(to: next) }
        #expect(step(.preparing))
        #expect(step(.requesting))
        #expect(step(.streaming(lastByteAt: nil)))
        #expect(step(.executingTool(tool: "read_file")))
        #expect(step(.streaming(lastByteAt: nil)))
        #expect(step(.finished))
    }

    @Test("Недопустимый переход не меняет фазу")
    func invalidTransitionKeepsPhase() {
        var machine = TurnPhaseMachine(phase: .finished)
        let moved = machine.move(to: .executingTool(tool: "read_file"))
        #expect(!moved)
        #expect(machine.phase == .finished)
        let restarted = machine.move(to: .preparing)
        #expect(restarted, "новый ход из терминальной фазы разрешён")
    }

    @Test("Из терминальных фаз можно только начать новый ход или вернуться в idle")
    func terminalMatrix() {
        let terminals: [TurnPhase] = [.finished, .failed(reason: "x"), .cancelled]
        let allowed: [TurnPhase] = [.preparing, .idle]
        for terminal in terminals {
            for target in allowed {
                #expect(TurnPhaseMachine.canMove(from: terminal, to: target),
                        "\(terminal) → \(target) должен быть разрешён")
            }
            #expect(!TurnPhaseMachine.canMove(from: terminal, to: .streaming(lastByteAt: nil)))
            #expect(!TurnPhaseMachine.canMove(from: terminal, to: .executingTool(tool: "x")))
        }
    }

    @Test("Ожидание одобрения и повтор достижимы из нужных фаз")
    func approvalAndRetry() {
        #expect(TurnPhaseMachine.canMove(from: .streaming(lastByteAt: nil), to: .awaitingApproval(tool: "write_file")))
        #expect(TurnPhaseMachine.canMove(from: .awaitingApproval(tool: "write_file"), to: .executingTool(tool: "write_file")))
        #expect(TurnPhaseMachine.canMove(from: .streaming(lastByteAt: nil), to: .retrying(attempt: 2, at: Date())))
        #expect(TurnPhaseMachine.canMove(from: .retrying(attempt: 2, at: Date()), to: .requesting))
        #expect(!TurnPhaseMachine.canMove(from: .preparing, to: .awaitingApproval(tool: "x")))
    }

    @Test("noteByte обновляет часы тишины только в streaming")
    func noteByte() {
        let date = Date(timeIntervalSince1970: 1_000)
        var streaming = TurnPhaseMachine(phase: .streaming(lastByteAt: nil))
        let noted = streaming.noteByte(at: date)
        #expect(noted)
        #expect(streaming.phase == .streaming(lastByteAt: date))
        var idle = TurnPhaseMachine()
        let notedFromIdle = idle.noteByte(at: date)
        #expect(!notedFromIdle, "из idle нет перехода в streaming")
        #expect(idle.phase == .idle)
    }

    @Test("Нативные вызовы без текста: requesting → инструмент разрешён")
    func requestingToTool() {
        #expect(TurnPhaseMachine.canMove(from: .requesting, to: .executingTool(tool: "read_file")))
        #expect(TurnPhaseMachine.canMove(from: .requesting, to: .awaitingApproval(tool: "write_file")))
        #expect(TurnPhaseMachine.canMove(from: .awaitingApproval(tool: "write_file"), to: .finished))
    }

    @Test("Активность всех фаз")
    func activityAllPhases() {
        let active: [TurnPhase] = [
            .preparing, .requesting, .streaming(lastByteAt: nil),
            .awaitingApproval(tool: "x"), .executingTool(tool: "x"),
            .retrying(attempt: 1, at: Date()),
        ]
        for phase in active { #expect(phase.isActive, "\(phase) активна") }
        for phase in [TurnPhase.idle, .finished, .failed(reason: "x"), .cancelled] {
            #expect(!phase.isActive, "\(phase) неактивна")
        }
    }

    @Test("Часы тишины не идут назад")
    func noteByteIsMonotonic() {
        let later = Date(timeIntervalSince1970: 2_000)
        let earlier = Date(timeIntervalSince1970: 1_000)
        var machine = TurnPhaseMachine(phase: .streaming(lastByteAt: later))
        _ = machine.noteByte(at: earlier)
        #expect(machine.phase == .streaming(lastByteAt: later))
    }

    @Test("Активность фазы: индикатор рисуется из одного состояния")
    func activity() {
        #expect(TurnPhase.requesting.isActive)
        #expect(TurnPhase.streaming(lastByteAt: Date()).isActive)
        #expect(TurnPhase.awaitingApproval(tool: "x").isActive)
        #expect(!TurnPhase.finished.isActive)
        #expect(!TurnPhase.failed(reason: "x").isActive)
        #expect(!TurnPhase.cancelled.isActive)
        #expect(!TurnPhase.idle.isActive)
    }

    @Test("Подпись индикатора: активные фазы названы, терминальные пусты")
    func labels() {
        #expect(TurnPhase.requesting.label != nil)
        #expect(TurnPhase.preparing.label != nil)
        #expect(TurnPhase.streaming(lastByteAt: nil).label != nil)
        #expect(TurnPhase.executingTool(tool: "grep").label?.contains("grep") == true)
        #expect(TurnPhase.awaitingApproval(tool: "write_file").label?.contains("write_file") == true)
        #expect(TurnPhase.retrying(attempt: 2, at: Date()).label?.contains("2") == true)
        #expect(TurnPhase.finished.label == nil)
        #expect(TurnPhase.failed(reason: "x").label == nil)
        #expect(TurnPhase.cancelled.label == nil)
        #expect(TurnPhase.idle.label == nil)
    }
}
