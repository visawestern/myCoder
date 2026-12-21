import Testing
@testable import MyCoderUI

@MainActor
@Suite("The console cursor does not publish stale frames", .timeLimit(.minutes(1)))
struct ChatConsoleCursorLogicTests {
    @Test("The cursor alternates while active and stops on the clock's failure")
    func normalBlink() async {
        enum Stop: Error { case clock }
        var frames: [Bool] = []
        var waits = 0
        await ChatConsoleCursorLogic.run(reduceMotion: false, wait: {
            waits += 1
            if waits == 3 { throw Stop.clock }
        }, show: { frames.append($0) })
        #expect(waits == 3)
        #expect(frames == [true, false, true])
    }

    @Test("Reduce Motion displays a fixed cursor without creating a timer")
    func noTimerForReduceMotion() async {
        var frames: [Bool] = []
        await ChatConsoleCursorLogic.run(reduceMotion: true, wait: {
            Issue.record("A reduced-motion cursor must not request a tick")
        }, show: { frames.append($0) })
        #expect(frames == [true])
    }

    @Test("A cancelled timer cannot overwrite the replacement fixed cursor", arguments: [true, false])
    func noFrameAfterCancel(throwAfterCancel: Bool) async {
        var frames: [Bool] = []
        let previous = Task { @MainActor in
            await ChatConsoleCursorLogic.run(reduceMotion: false, wait: {
                // At the fake clock's wake-up, cancel the old task without
                // waiting for its scheduling to interrupt a real timer.
                withUnsafeCurrentTask { $0?.cancel() }
                #expect(Task.isCancelled)
                // The replacement is a fresh task, just like SwiftUI's task(id:).
                // Its fixed frame completes before the cancelled clock returns.
                await Task { @MainActor in
                    #expect(!Task.isCancelled)
                    await ChatConsoleCursorLogic.run(reduceMotion: true, show: { frames.append($0) })
                }.value
                if throwAfterCancel { try Task.checkCancellation() }
            }, show: { frames.append($0) })
        }
        await previous.value
        #expect(frames == [true, true])
    }
}
