import Synchronization
import Testing
import MyCoderTestSupport

@Suite("Listener fixture deadline reads")
struct ListenerFixtureWaitTests {
    @Test("A readiness receipt that existed before the deadline survives a late wake")
    func readyBeforeSchedulerWake() async throws {
        let clock = ScriptedClock(resumeAt: .seconds(6))
        let observed = try await ListenerFixtureWait.first(clock, timeout: .seconds(5)) {
            clock.now.offset >= .milliseconds(10) ? UInt16(42_000) : nil
        }
        #expect(observed == 42_000)
        #expect(clock.requests == [.milliseconds(20)])
    }

    @Test("Still absent at the last sample fails without another sleep")
    func missingAfterSchedulerWake() async throws {
        let clock = ScriptedClock(resumeAt: .seconds(6))
        var reads = 0
        let observed: UInt16? = try await ListenerFixtureWait.first(clock, timeout: .seconds(5)) {
            reads += 1
            return nil
        }
        #expect(observed == nil)
        #expect(reads == 2)
        #expect(clock.requests == [.milliseconds(20)])
    }

    @Test("Last sleep is clipped to the deadline")
    func sleepsStayInsideBudget() async throws {
        let clock = ScriptedClock()
        let observed: UInt16? = try await ListenerFixtureWait.first(clock, timeout: .milliseconds(35)) { nil }
        #expect(observed == nil)
        #expect(clock.requests == [.milliseconds(20), .milliseconds(35)])
        #expect(clock.now.offset == .milliseconds(35))
    }

    @Test("Cancelled wait does not accept or look at a ready result")
    func cancellationTakesPriority() async {
        let clock = ScriptedClock()
        await #expect(throws: CancellationError.self) {
            try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await ListenerFixtureWait.first(clock, timeout: .seconds(5)) {
                    Issue.record("Cancelled wait must not probe")
                    return UInt16(42_000)
                }
            }.value
        }
        #expect(clock.requests.isEmpty)
    }
}

private final class ScriptedClock: Clock {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Self { Self(offset: offset + duration) }
        func duration(to other: Self) -> Duration { other.offset - offset }
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.offset < rhs.offset }
    }

    private struct State {
        var instant = Instant(offset: .zero)
        var requests: [Duration] = []
    }

    private let state = Mutex(State())
    private let resumeAt: Duration?

    init(resumeAt: Duration? = nil) { self.resumeAt = resumeAt }

    var now: Instant { state.withLock { $0.instant } }
    var minimumResolution: Duration { .nanoseconds(1) }
    var requests: [Duration] { state.withLock { $0.requests } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        state.withLock {
            $0.requests.append(deadline.offset)
            $0.instant = Instant(offset: max(deadline.offset, resumeAt ?? deadline.offset))
        }
    }
}
