import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

extension RotatingChatTransportTests {
    private final class RecheckClock: Sendable {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        private let elapsed = Mutex<TimeInterval>(0)

        var now: Date { elapsed.withLock { start.addingTimeInterval($0) } }

        func advance(by step: TimeInterval) {
            elapsed.withLock { $0 += step }
        }
    }

    private enum RecheckFixtureError: Error { case invalidWait }

    @MainActor
    @Test("7.3: an active rotation waits exactly five minutes, then only a real success clears the warning")
    func activeCooldownRecheckMatchesProviderHealth() async throws {
        let a = host()
        let b = host()
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let clock = RecheckClock()
        let deadline = clock.start.addingTimeInterval(300)
        let reported = clock.start.addingTimeInterval(40_000)
        let health = ProviderHealthStore()
        let cooldowns = ModelCooldownStore()
        let targets = [a, b].map {
            RotationTarget(providerID: $0, baseURL: "http://\($0)/v1", apiKey: nil, model: "same")
        }
        let primary = targets[0]
        let limited = (429, Data("free_tier_limit [retry-after: 40000]".utf8))
        FakeProvider.register(host: a, responses: [limited, (200, sse("recovered"))])
        FakeProvider.register(host: b, responses: [limited])

        let transport = RotatingChatTransport(
            targets: targets, onProviderHealth: { health.record($0) }, session: session,
            cooldowns: cooldowns, rotationNow: { clock.now },
            rotationSleep: { step in
                let now = clock.now
                guard step > 0, now.addingTimeInterval(step) <= deadline else {
                    throw RecheckFixtureError.invalidWait
                }
                #expect(FakeProvider.count(host: a) == 1)
                #expect(FakeProvider.count(host: b) == 1)
                if now == clock.start {
                    await MainActor.run {
                        let state = health.state(for: a)
                        #expect(state == .limited(until: deadline, claimedReset: reported))
                        #expect(ProviderHealthLogic.level(for: state) == .warning)
                        let label = ProviderHealthLogic.label(for: state, now: now.addingTimeInterval(1))
                        #expect(label.hasPrefix(L.t("limit, check in %@", "4:59")))
                        #expect(cooldowns.cooldown(for: primary.key, now: now) == deadline)
                        #expect(cooldowns.claimedReset(for: primary.key) == reported)
                    }
                }
                clock.advance(by: step)
            })

        let request = TurnRequest(messages: [], model: "same")
        let events = try await collect(transport.stream(request))
        #expect(clock.now == deadline)
        #expect(events.contains(.retryWaiting(attempt: nil, until: deadline)))
        #expect(events.contains(.notice(RotatingChatTransport.note(for: .checking(target: primary), now: deadline))))
        #expect(events.contains(.text("recovered")))
        #expect(FakeProvider.count(host: a) == 2)
        #expect(FakeProvider.count(host: b) == 1)
        #expect(ProviderHealthLogic.level(for: health.state(for: a)) == .ok)
        #expect(ProviderHealthLogic.level(for: health.state(for: b)) == .warning)
        #expect(cooldowns.availability(for: primary.key, now: deadline) == .working)
    }

    @MainActor
    @Test("7.3: a healthy backup leaves recheck to a later turn; reaching the deadline alone does not send")
    func idleCooldownDoesNotDispatch() async throws {
        let a = host()
        let b = host()
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let clock = RecheckClock()
        let deadline = clock.start.addingTimeInterval(300)
        let health = ProviderHealthStore()
        let cooldowns = ModelCooldownStore()
        let targets = [a, b].map {
            RotationTarget(providerID: $0, baseURL: "http://\($0)/v1", apiKey: nil, model: "same")
        }
        FakeProvider.register(host: a, responses: [
            (429, Data("free_tier_limit".utf8)), (200, sse("priority"))
        ])
        FakeProvider.register(host: b, responses: [(200, sse("backup"))])
        let transport = RotatingChatTransport(
            targets: targets, onProviderHealth: { health.record($0) }, session: session,
            cooldowns: cooldowns, rotationNow: { clock.now },
            rotationSleep: { _ in throw RecheckFixtureError.invalidWait })
        let request = TurnRequest(messages: [], model: "same")
        let first = try await collect(transport.stream(request))
        #expect(first.contains(.text("backup")))
        #expect(health.state(for: a) == .limited(until: deadline, claimedReset: nil))
        #expect(health.state(for: b) == .ok)

        clock.advance(by: 299)
        let before = try await collect(transport.stream(request))
        #expect(before.contains(.text("backup")))
        #expect(FakeProvider.count(host: a) == 1)
        #expect(FakeProvider.count(host: b) == 2)

        clock.advance(by: 1)
        #expect(cooldowns.availability(for: targets[0].key, now: clock.now) == .checkDue(since: deadline))
        #expect(ProviderHealthLogic.level(for: health.state(for: a)) == .warning)
        #expect(FakeProvider.count(host: a) == 1)

        let after = try await collect(transport.stream(request))
        #expect(after.contains(.text("priority")))
        #expect(FakeProvider.count(host: a) == 2)
        #expect(FakeProvider.count(host: b) == 2)
        #expect(health.state(for: a) == .ok)
        #expect(health.state(for: b) == .ok)
    }
}
