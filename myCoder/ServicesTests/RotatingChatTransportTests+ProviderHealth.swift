import Foundation
import Observation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

extension RotatingChatTransportTests {
    private enum InBandFailure: String, CaseIterable, Sendable {
        case limit = "free_tier_limit"
        case forbiddenQuota = "403"
        case key = "invalid_api_key"
        case unavailable = "upstream_error"

        var message: String {
            switch self {
            case .limit: return "try again in 9 minutes"
            case .forbiddenQuota: return "free_tier_limit: try again in 9 minutes"
            case .key: return "credentials refused"
            case .unavailable: return "synthetic outage"
            }
        }
    }

    @MainActor
    private final class HealthRecorder {
        let store = ProviderHealthStore()
        var reports: [ProviderHealthReport] = []

        func record(_ report: ProviderHealthReport) {
            reports.append(report)
            store.record(report)
        }
    }

    /// Holds one mocked request without blocking its URLSession delegate queue.
    final class FirstResponseGate: Sendable {
        // The immutable reply has a weak URLProtocol reference. URLProtocol
        // accepts asynchronous client callbacks; the gate takes the reply once.
        private struct Reply: @unchecked Sendable {
            let deliver: () -> Void
        }

        private struct State: Sendable {
            var released = false
            var pending: Reply?
        }
        private let state = Mutex(State())
        private let activity = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

        func hold(_ respond: @escaping () -> Void) {
            let released = state.withLock {
                if $0.released { return true }
                $0.pending = Reply(deliver: respond)
                return false
            }
            activity.continuation.yield(())
            activity.continuation.finish()
            if released { respond() }
        }

        func waitForRequest() async -> Bool {
            var iterator = activity.stream.makeAsyncIterator()
            return await iterator.next() != nil
        }

        func release() {
            let pending = state.withLock { state in
                state.released = true
                let pending = state.pending
                state.pending = nil
                return pending
            }
            pending?.deliver()
        }
    }

    @MainActor
    @Observable
    fileprivate final class HealthSelection {
        var providerID: String

        init(_ providerID: String) { self.providerID = providerID }
    }

    private enum HealthFixtureFailure: Error { case pauseObserved }

    @MainActor
    @Test("7.3: actual late HTTP 429 follows A after B succeeds; only A's next success clears it",
          .timeLimit(.minutes(1)))
    func lateLimitStaysWithDispatchedProvider() async throws {
        let a = host()
        let b = host()
        let gate = FirstResponseGate()
        let selection = HealthSelection(a)
        let session = session()
        let recorder = HealthRecorder()
        let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        let cooldowns = ModelCooldownStore()
        let deadline = time.withLock { $0.addingTimeInterval(300) }
        let request = TurnRequest(messages: [], model: "same")
        FakeProvider.register(host: a, responses: [
            (429, Data("free_tier_limit".utf8)), (200, sse("A recovered"))
        ], firstResponseGate: gate)
        FakeProvider.register(host: b, responses: [(200, sse("B works"))])

        func transport(_ host: String) -> RotatingChatTransport {
            RotatingChatTransport(
                targets: [RotationTarget(providerID: host, baseURL: "http://\(host)/v1",
                                         apiKey: nil, model: "same")],
                onProviderHealth: { recorder.record($0) }, session: session,
                cooldowns: cooldowns, rotationNow: { time.withLock { $0 } },
                rotationSleep: { _ in throw HealthFixtureFailure.pauseObserved })
        }

        let old = transport(a)
        let requestA = Task { try await collect(old.stream(request)) }
        defer {
            requestA.cancel()
            gate.release()
            session.finishTasksAndInvalidate()
        }
        let started = await gate.waitForRequest()
        try #require(started)
        #expect(FakeProvider.count(host: a) == 1)
        #expect(recorder.reports.isEmpty)

        selection.providerID = b
        let changesB = Mutex(0)
        withObservationTracking {
            #expect(ProviderHealthLogic.level(for: recorder.store.state(for: selection.providerID)) == .unknown)
        } onChange: {
            changesB.withLock { $0 += 1 }
        }
        let bEvents = try await collect(transport(b).stream(request))
        #expect(bEvents.contains(.text("B works")))
        #expect(recorder.reports.map(\.providerID) == [b])
        #expect(changesB.withLock { $0 } == 1)
        #expect(ProviderHealthLogic.level(for: recorder.store.state(for: selection.providerID)) == .ok)
        #expect(recorder.store.state(for: a) == nil)

        gate.release()
        await #expect(throws: HealthFixtureFailure.pauseObserved) { _ = try await requestA.value }
        #expect(recorder.reports.map(\.providerID) == [b, a])
        #expect(selection.providerID == b)
        #expect(ProviderHealthLogic.level(for: recorder.store.state(for: selection.providerID)) == .ok)
        #expect(FakeProvider.count(host: a) == 1)

        selection.providerID = a
        let changesA = Mutex(0)
        withObservationTracking {
            let state = recorder.store.state(for: selection.providerID)
            #expect(state == .limited(until: deadline, claimedReset: nil))
            #expect(ProviderHealthLogic.level(for: state) == .warning)
        } onChange: {
            changesA.withLock { $0 += 1 }
        }
        time.withLock { $0 = deadline }
        #expect(FakeProvider.count(host: a) == 1)
        #expect(ProviderHealthLogic.level(for: recorder.store.state(for: selection.providerID)) == .warning)
        let recovered = try await collect(transport(a).stream(request))
        #expect(recovered.contains(.text("A recovered")))
        #expect(recorder.reports.map(\.providerID) == [b, a, a])
        #expect(changesA.withLock { $0 } == 1)
        #expect(ProviderHealthLogic.level(for: recorder.store.state(for: selection.providerID)) == .ok)
        #expect(recorder.store.state(for: b) == .ok)
        #expect(FakeProvider.count(host: a) == 2)
        #expect(FakeProvider.count(host: b) == 1)
    }

    @MainActor
    @Test("7.3: a retained partial SSE error updates only its provider and real success clears it",
          arguments: InBandFailure.allCases)
    private func providerHealthTracksPartialSSE(failure: InBandFailure) async throws {
        let a = host()
        let b = host()
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let recorder = HealthRecorder()
        let makeTransport = { (host: String) in
            RotatingChatTransport(
                targets: [RotationTarget(providerID: host, baseURL: "http://\(host)/v1", apiKey: nil, model: "same")],
                onProviderHealth: { recorder.record($0) }, session: session)
        }
        let partial = Data("""
        data: {"choices":[{"delta":{"content":"partial"}}]}

        data: {"error":{"code":"\(failure.rawValue)","message":"\(failure.message)"}}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: a, responses: [(200, partial), (200, sse("recovered"))])
        FakeProvider.register(host: b, responses: [(200, sse("other"))])

        let request = TurnRequest(messages: [], model: "same")
        _ = try await collect(makeTransport(b).stream(request))
        let transport = makeTransport(a)
        let events = try await collect(transport.stream(request))

        #expect(events.contains(.text("partial")))
        #expect(events.contains(.finish(reason: nil)))
        #expect(events.contains(.notice(L.t("The provider reported a stream error. The answer may be incomplete."))))
        #expect(transport.lastSuccessfulAssignment() == nil)
        #expect(recorder.reports.map(\.providerID) == [b, a])
        #expect(recorder.store.state(for: b) == .ok)
        let state = try #require(recorder.store.state(for: a))
        switch failure {
        case .limit, .forbiddenQuota:
            guard case .limited(let until, let reset) = state else {
                Issue.record("Expected quota warning for the structured code")
                return
            }
            let claimed = try #require(reset)
            #expect(claimed.timeIntervalSince(until) == 240)
            #expect(ProviderHealthLogic.level(for: state) == .warning)
            #expect(ProviderHealthLogic.label(for: state, now: until.addingTimeInterval(-299)).contains("4:59"))
        case .key:
            #expect(state == .keyRejected)
        case .unavailable:
            #expect(state == .unavailable(reason: failure.message))
        }
        #expect(FakeProvider.count(host: a) == 1, "Partial text must not trigger a retry or replacement here")

        let recovered = try await collect(transport.stream(request))
        #expect(recovered.contains(.text("recovered")))
        #expect(recorder.reports.map(\.providerID) == [b, a, a])
        #expect(recorder.store.state(for: a) == .ok)
        #expect(recorder.store.state(for: b) == .ok)
        #expect(transport.lastSuccessfulAssignment()?.providerID == a)
    }

    @MainActor
    @Test("7.3: a JSON response with text and an error cannot mark a provider healthy",
          arguments: [false, true])
    func providerHealthTracksPartialJSON(explicitFallback: Bool) async throws {
        let host = host()
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let recorder = HealthRecorder()
        let partial = Data("""
        {"choices":[{"message":{"content":"partial"}}],"error":{"message":"synthetic outage"}}
        """.utf8)
        let result = (200, partial)
        FakeProvider.register(host: host, responses: explicitFallback ? [(501, Data()), result] : [result])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: host, baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            onProviderHealth: { recorder.record($0) }, session: session,
            fallbackTransport: URLSessionDirectChatTransport(session: session))

        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains(.text("partial")))
        #expect(events.contains(.finish(reason: nil)))
        #expect(transport.lastSuccessfulAssignment() == nil)
        #expect(recorder.reports.map(\.providerID) == [host])
        #expect(recorder.store.state(for: host) == .unavailable(reason: "synthetic outage"))
        #expect(FakeProvider.count(host: host) == (explicitFallback ? 2 : 1))
    }
}
