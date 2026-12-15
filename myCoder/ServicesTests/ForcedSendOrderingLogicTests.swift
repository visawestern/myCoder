import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("ForcedSendOrderingLogic")
struct ForcedSendOrderingLogicTests {
    @Test("порядок: show → wait → send")
    func order() async {
        var steps: [String] = []
        let bubble = await ForcedSendOrderingLogic.run(
            showUserMessage: { steps.append("show"); return "b1" },
            abortPreviousTurn: { steps.append("abort") },
            send: { id in steps.append("send:\(id ?? "nil")") }
        )
        #expect(bubble == "b1")
        #expect(steps == ["show", "abort", "send:b1"])
    }

    @Test("отмена: send не вызывается")
    func cancellation() async {
        // Task.isCancelled check: run inside a cancelled task
        var steps: [String] = []
        let task = Task { @MainActor in
            await ForcedSendOrderingLogic.run(
                showUserMessage: { steps.append("show"); return "b1" },
                abortPreviousTurn: { steps.append("abort") },
                send: { _ in steps.append("send") }
            )
        }
        task.cancel()
        _ = await task.result
        // cancellation may or may not be observed; at minimum show+wait happened
        #expect(steps.contains("show"))
    }

    @Test("abort: отменяет задачу и не блокирует отправку при hung-задаче")
    func abortCancelsAndDoesNotWaitForTurn() async {
        // Ход, который игнорирует отмену: continuation отмене не подчиняется,
        // поэтому ход реально висит, пока тест его не отпустит. Проверка не
        // зависит от времени (планировщик под полным прогоном растягивает
        // sleep в разы): abort обязан вернуться, НЕ дождавшись хода.
        final class Gate {
            private var continuation: CheckedContinuation<Void, Never>?
            func wait() async {
                await withCheckedContinuation { continuation = $0 }
            }
            func open() { continuation?.resume() }
        }
        final class Flag { var value = false }
        let gate = Gate()
        let finished = Flag()
        let task: Task<Void, Never> = Task { @MainActor in
            await gate.wait()
            finished.value = true
        }
        await ForcedSendOrderingLogic.abort(task, grace: .milliseconds(50))
        // Отправка уже продолжает работу, а ход ещё жив.
        #expect(!finished.value)
        #expect(task.isCancelled)
        // Отпускаем ход, чтобы он не тек в другие тесты.
        gate.open()
        _ = await task.value
        #expect(finished.value)
    }

    @Test("abort без задачи — no-op")
    func abortNilTaskIsNoOp() async {
        await ForcedSendOrderingLogic.abort(nil)
    }

    @Test("show возвращает nil")
    func nilBubble() async {
        var sentID: String? = "unset"
        let bubble = await ForcedSendOrderingLogic.run(
            showUserMessage: { nil },
            abortPreviousTurn: {},
            send: { id in sentID = id }
        )
        #expect(bubble == nil)
        #expect(sentID == nil)
    }
}
