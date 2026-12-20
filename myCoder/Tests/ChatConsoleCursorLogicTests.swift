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
        let gate = CursorWaitGate()
        var frames: [Bool] = []
        let previous = Task {
            await ChatConsoleCursorLogic.run(reduceMotion: false, wait: {
                await gate.wait()
                if throwAfterCancel { try Task.checkCancellation() }
            }, show: { frames.append($0) })
        }
        await gate.waitForSuspension()
        previous.cancel()
        // Mirrors a new SwiftUI task replacing the old one on preference change.
        await ChatConsoleCursorLogic.run(reduceMotion: true, show: { frames.append($0) })
        gate.release()
        await previous.value
        #expect(frames == [true, true])
    }
}

@MainActor
private final class CursorWaitGate {
    private let started = AsyncStream<Void>.makeStream()
    private var parked: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            parked = continuation
            started.continuation.yield(())
            started.continuation.finish()
        }
    }

    func waitForSuspension() async {
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func release() {
        let parked = parked
        self.parked = nil
        parked?.resume()
    }
}
