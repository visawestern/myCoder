import Foundation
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
