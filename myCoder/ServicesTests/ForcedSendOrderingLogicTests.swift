import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("ForcedSendOrderingLogic")
struct ForcedSendOrderingLogicTests {
    @MainActor
    private final class Recorder {
        var steps: [String] = []
        var sentID: String? = "unset"
    }

    @MainActor
    private final class HeldTurn {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var finished = false

        func run(entered: AsyncStream<Void>.Continuation) async {
            await withCheckedContinuation {
                continuation = $0
                entered.yield(())
                entered.finish()
            }
            finished = true
        }

        func release() {
            let pending = continuation
            continuation = nil
            pending?.resume()
        }
    }

    @Test("порядок: show → wait → send")
    func order() async {
        let recorder = Recorder()
        let bubble = await ForcedSendOrderingLogic.run(
            showUserMessage: { @MainActor @Sendable in
                recorder.steps.append("show")
                return "b1"
            },
            abortPreviousTurn: { @MainActor @Sendable in recorder.steps.append("abort") },
            send: { @MainActor @Sendable id in recorder.steps.append("send:\(id ?? "nil")") }
        )
        #expect(bubble == "b1")
        #expect(recorder.steps == ["show", "abort", "send:b1"])
    }

    @Test("отмена: send не вызывается")
    func cancellation() async {
        let recorder = Recorder()
        let task = Task { @MainActor in
            await ForcedSendOrderingLogic.run(
                showUserMessage: { @MainActor @Sendable in
                    recorder.steps.append("show")
                    return "b1"
                },
                abortPreviousTurn: { @MainActor @Sendable in
                    recorder.steps.append("abort")
                    withUnsafeCurrentTask { $0?.cancel() }
                },
                send: { @MainActor @Sendable _ in recorder.steps.append("send") }
            )
        }
        let bubble = await task.value
        #expect(bubble == "b1")
        #expect(recorder.steps == ["show", "abort"])
    }

    @Test("abort: отменяет задачу и не блокирует отправку при hung-задаче")
    func abortCancelsAndDoesNotWaitForTurn() async {
        let (readiness, entered) = AsyncStream<Void>.makeStream()
        let turn = HeldTurn()
        let task = Task { @MainActor in await turn.run(entered: entered) }
        var iterator = readiness.makeAsyncIterator()
        #expect(await iterator.next() != nil, "the old turn must already be suspended")

        // A broken abort must fail the unfinished assertion, not hang this suite.
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            turn.release()
        }
        defer { watchdog.cancel() }

        // Cancellation does not open the continuation. Abort must return before release.
        await ForcedSendOrderingLogic.abort(task, grace: .milliseconds(50))
        #expect(!turn.finished)
        #expect(task.isCancelled)

        turn.release()
        await task.value
        #expect(turn.finished)
    }

    @Test("Force can interrupt only the original saved owner; idle may start without stopping another chat")
    func exactSavedOwnerAdmission() {
        #expect(!ForcedSendOrderingLogic.canInterruptSavedChat(target: "B", observedOwners: ["A"], hasActiveWork: true))
        #expect(!ForcedSendOrderingLogic.canInterruptSavedChat(target: "B", observedOwners: ["B", "A"], hasActiveWork: true))
        #expect(!ForcedSendOrderingLogic.canInterruptSavedChat(target: "B", observedOwners: [], hasActiveWork: true))
        #expect(!ForcedSendOrderingLogic.canInterruptSavedChat(target: "B", observedOwners: [""], hasActiveWork: true))
        #expect(!ForcedSendOrderingLogic.canInterruptSavedChat(target: "é", observedOwners: ["e\u{301}"], hasActiveWork: true))
        #expect(ForcedSendOrderingLogic.canInterruptSavedChat(target: "B", observedOwners: ["B", "B"], hasActiveWork: true))
        #expect(ForcedSendOrderingLogic.canInterruptSavedChat(target: "B", observedOwners: [], hasActiveWork: false))
    }

    @Test("abort без задачи — no-op")
    func abortNilTaskIsNoOp() async {
        await ForcedSendOrderingLogic.abort(nil)
    }

    @Test("show возвращает nil")
    func nilBubble() async {
        let recorder = Recorder()
        let bubble = await ForcedSendOrderingLogic.run(
            showUserMessage: { @MainActor @Sendable in nil },
            abortPreviousTurn: { @MainActor @Sendable in },
            send: { @MainActor @Sendable id in recorder.sentID = id }
        )
        #expect(bubble == nil)
        #expect(recorder.sentID == nil)
    }
}
