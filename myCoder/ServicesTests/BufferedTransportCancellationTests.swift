import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Buffered transport cancellation contract (2.2)")
struct BufferedTransportCancellationTests {
    enum Route: String, CaseIterable, Sendable {
        case externalAgent
        case sessionLoop
    }

    private final class Probe: Sendable {
        let sent = Mutex<[String]>([])
        let cancelsBeforeReturning: Bool

        init(cancelsBeforeReturning: Bool = false) {
            self.cancelsBeforeReturning = cancelsBeforeReturning
        }

        /// - Input: an opaque fixture request. - Output: the fixture reply.
        /// - What: optionally cancels its own task while still returning a late reply.
        /// - Dependencies: Mutex, withUnsafeCurrentTask.
        func reply(_ request: String) async -> String {
            sent.withLock { $0.append(request) }
            await Task.yield()
            if cancelsBeforeReturning { withUnsafeCurrentTask { $0?.cancel() } }
            return "Final fixture reply."
        }
    }

    @Test("An already cancelled step does not start a buffered request", arguments: Route.allCases)
    func cancelledBeforeSending(route: Route) async {
        let probe = Probe()
        let task = Task { try await Self.run(route, probe: probe, cancelBeforeSending: true) }
        let outcome = await task.result
        #expect(Self.isCancelled(outcome))
        #expect(probe.sent.withLock { $0.isEmpty })
    }

    @Test("A buffered reply arriving after cancellation cannot finish a turn", arguments: Route.allCases)
    func lateReplyIsDiscarded(route: Route) async {
        let probe = Probe(cancelsBeforeReturning: true)
        let task = Task { try await Self.run(route, probe: probe, cancelBeforeSending: false) }
        let outcome = await task.result
        #expect(Self.isCancelled(outcome))
        #expect(probe.sent.withLock { $0.count } == 1)
    }

    @Test("Ordinary buffered responses still produce one text event and a successful finish", arguments: Route.allCases)
    func successfulStream(route: Route) async throws {
        let probe = Probe()
        let events = try await Self.run(route, probe: probe, cancelBeforeSending: false)
        #expect(events == [.text("Final fixture reply."), .finish(reason: "stop")])
        let expected = route == .externalAgent ? "Fixture agent request." : "Fixture session follow-up."
        #expect(probe.sent.withLock { $0 } == [expected])
    }

    /// - Input: adapter selection, synthetic handler and optional pre-cancellation.
    /// - Output: actual events from the adapter.
    /// - What: consumes the existing first session reply before exercising that adapter's send.
    /// - Dependencies: ExternalAgentTransport, SessionLoopTransport.
    private static func run(_ route: Route, probe: Probe, cancelBeforeSending: Bool) async throws -> [TransportEvent] {
        let request = TurnRequest(messages: [DirectChatMessage(role: "user", content: "Fixture session follow-up.")],
                                  model: "fixture")
        let adapter: any ChatTransport
        switch route {
        case .externalAgent:
            adapter = ExternalAgentTransport {
                await ExternalAgentReply(text: probe.reply("Fixture agent request."))
            }
        case .sessionLoop:
            let loop = SessionLoopTransport(firstResponse: "Initial fixture reply.", send: probe.reply)
            let first = try await collect(try await loop.stream(request))
            #expect(first == [.text("Initial fixture reply."), .finish(reason: "stop")])
            #expect(probe.sent.withLock { $0.isEmpty })
            adapter = loop
        }
        if cancelBeforeSending { withUnsafeCurrentTask { $0?.cancel() } }
        return try await collect(try await adapter.stream(request))
    }

    /// - Input: actual adapter stream. - Output: its complete event list.
    /// - What: consumes the stream, propagating transport failure. - Dependencies: TransportEvent.
    private static func collect(_ stream: AsyncThrowingStream<TransportEvent, Error>) async throws -> [TransportEvent] {
        var events: [TransportEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    /// - Input: observed task outcome. - Output: true only for cancellation.
    /// - What: distinguishes a stopped turn from an empty successful stream. - Dependencies: CancellationError.
    private static func isCancelled(_ result: Result<[TransportEvent], Error>) -> Bool {
        if case .failure(let error) = result { return error is CancellationError }
        return false
    }
}
