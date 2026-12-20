import Foundation
import Testing
@testable import MyCoderServices

@Suite("Provider quota card — exact local provider window")
struct ProviderQuotaWindowTests {
    @Test("Global key/model windows and overlapping IDs cannot fill an unknown provider card")
    func exactProviderScope() async throws {
        let gate = QuotaGate()
        let now = Date(timeIntervalSince1970: 130)
        let limits = QuotaGate.Limits()

        // The member is an opaque synthetic label in memory, not an API credential.
        try await gate.acquire(providerID: "alpha-next", model: "model:alpha",
                               apiKey: "inert-fixture-member", limits: limits, tokenEstimate: 1, now: now)
        #expect(await gate.providerQuotaWindow(for: "alpha", now: now) == nil)
        #expect(await gate.providerQuotaWindow(for: "unobserved", now: now) == nil)
        #expect(await gate.providerQuotaWindow(for: "", now: now) == nil)

        let sibling = try #require(await gate.providerQuotaWindow(for: "alpha-next", now: now))
        #expect(sibling.providerID == "alpha-next")
        #expect(sibling.expiresAt == Date(timeIntervalSince1970: 180))
        let globalRows = await gate.snapshot()
        #expect(globalRows.contains { $0.kind == .model })
        #expect(globalRows.contains { $0.kind == .apiKey })

        try await gate.acquire(providerID: "alpha", model: "unrelated-name", apiKey: nil,
                               limits: limits, tokenEstimate: 1, now: now)
        let own = try #require(await gate.providerQuotaWindow(for: "alpha", now: now))
        #expect(own.providerID == "alpha")
        #expect(own.expiresAt == Date(timeIntervalSince1970: 180))
    }

    @Test("Reading the card does not reserve quota, and an expired window has no current status")
    func readDoesNotReserveOrReset() async throws {
        let gate = QuotaGate()
        let now = Date(timeIntervalSince1970: 136)
        let limits = QuotaGate.Limits(provider: .init(requestLimit: 1, tokenQuota: 0))
        try await gate.acquire(providerID: "alpha", model: "spring", apiKey: nil,
                               limits: limits, tokenEstimate: 1, now: now)

        for _ in 0..<2 {
            let snapshot = try #require(await gate.providerQuotaWindow(for: "alpha", now: now))
            #expect(snapshot.expiresAt == Date(timeIntervalSince1970: 180))
        }
        let duringWindow = await gate.decide(providerID: "alpha", model: "spring", primaryKey: nil,
                                            pool: [], limits: limits, tokenEstimate: 1, now: now)
        #expect(duringWindow.waitSeconds == 44)
        let reset = Date(timeIntervalSince1970: 180)
        #expect(await gate.providerQuotaWindow(for: "alpha", now: reset) == nil)
        let afterWindow = await gate.decide(providerID: "alpha", model: "spring", primaryKey: nil,
                                           pool: [], limits: limits, tokenEstimate: 1, now: reset)
        #expect(afterWindow.waitSeconds == 0)
    }

}

@Suite("Provider quota card — expiry and stale response ownership")
struct ProviderQuotaCardPresentationTests {
    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    @Test("The sampled window shows an exact absolute expiry, not a fixed countdown")
    func exactExpiryInPresentation() async throws {
        let gate = QuotaGate()
        let now = date(163)
        try await gate.acquire(providerID: "alpha", model: "fixture", apiKey: nil,
                               limits: .init(), tokenEstimate: 1, now: now)
        let sample = try #require(await gate.providerQuotaWindow(for: "alpha", now: now))
        let scope = ProviderQuotaCardPresentation.Scope(providerID: "alpha", gate: gate)
        var presentation = ProviderQuotaCardPresentation()
        let token = presentation.begin(scope)
        #expect(sample.expiresAt == date(180))
        #expect(presentation.receive(sample, for: token, now: date(170)) == 10)
        #expect(presentation.window(for: scope, now: date(179.999)) == sample)
        #expect(presentation.window(for: scope, now: date(180)) == nil)
        presentation.expire(token)
        #expect(presentation.window(for: scope, now: date(179)) == nil)

        let late = presentation.begin(scope)
        #expect(presentation.receive(sample, for: late, now: date(180)) == nil)
        #expect(presentation.window(for: scope, now: date(180)) == nil)
    }

    @Test("Delayed response and timer cannot cross provider, gate, or repeated selection")
    func delayedResponsesAndTimersAreScoped() async throws {
        let gate = QuotaGate()
        let anotherGate = QuotaGate()
        let now = date(160)
        for (owner, id) in [(gate, "alpha"), (gate, "alpha-next"), (anotherGate, "alpha")] {
            try await owner.acquire(providerID: id, model: "fixture", apiKey: nil,
                                    limits: .init(), tokenEstimate: 1, now: now)
        }
        let a = ProviderQuotaCardPresentation.Scope(providerID: "alpha", gate: gate)
        let b = ProviderQuotaCardPresentation.Scope(providerID: "alpha-next", gate: gate)
        let sameIDOtherGate = ProviderQuotaCardPresentation.Scope(providerID: "alpha", gate: anotherGate)
        let sampleA = try #require(await gate.providerQuotaWindow(for: "alpha", now: now))
        let sampleB = try #require(await gate.providerQuotaWindow(for: "alpha-next", now: now))
        let sampleOther = try #require(await anotherGate.providerQuotaWindow(for: "alpha", now: now))

        var view = ProviderQuotaCardPresentation()
        let oldA = view.begin(a)
        let currentB = view.begin(b)
        #expect(view.receive(sampleB, for: currentB, now: now) == 20)
        #expect(view.receive(sampleA, for: oldA, now: now) == nil)
        view.expire(oldA)
        #expect(view.window(for: b, now: now) == sampleB)

        let changedGate = view.begin(sameIDOtherGate)
        #expect(view.receive(sampleOther, for: changedGate, now: now) == 20)
        #expect(view.receive(sampleA, for: oldA, now: now) == nil)
        view.expire(oldA)
        #expect(view.window(for: sameIDOtherGate, now: now) == sampleOther)
        #expect(view.window(for: a, now: now) == nil)

        let newA = view.begin(a)
        #expect(view.receive(sampleA, for: newA, now: now) == 20)
        #expect(view.receive(sampleA, for: oldA, now: now) == nil)
        view.expire(oldA)
        #expect(view.window(for: a, now: now) == sampleA)
        view.expire(newA)
        #expect(view.window(for: a, now: now) == nil)
    }

    @Test("A delayed async task cannot repaint the current card")
    @MainActor
    func suspendedCallbackLosesOwnership() async throws {
        let gate = QuotaGate()
        let now = date(160)
        for id in ["alpha", "alpha-next"] {
            try await gate.acquire(providerID: id, model: "fixture", apiKey: nil,
                                   limits: .init(), tokenEstimate: 1, now: now)
        }
        let sampleA = try #require(await gate.providerQuotaWindow(for: "alpha", now: now))
        let sampleB = try #require(await gate.providerQuotaWindow(for: "alpha-next", now: now))
        let scopeA = ProviderQuotaCardPresentation.Scope(providerID: "alpha", gate: gate)
        let scopeB = ProviderQuotaCardPresentation.Scope(providerID: "alpha-next", gate: gate)
        var view = ProviderQuotaCardPresentation()
        let old = view.begin(scopeA)
        let pipe = AsyncStream<Void>.makeStream()
        let reply = Task { @MainActor in
            for await _ in pipe.stream {
                return view.receive(sampleA, for: old, now: now)
            }
            return nil
        }

        let visible = view.begin(scopeB)
        #expect(view.receive(sampleB, for: visible, now: now) == 20)
        pipe.continuation.yield(())
        pipe.continuation.finish()
        #expect(await reply.value == nil)
        #expect(view.window(for: scopeB, now: now) == sampleB)
    }

    @Test("Cancellation of the actual local expiry wait yields no expiry permission")
    func expiryWaitHonorsCancellation() async {
        let localWait = Task { await ProviderQuotaCardPresentation.waitForExpiry(after: 60) }
        localWait.cancel()
        #expect(await localWait.value == false)
        #expect(await ProviderQuotaCardPresentation.waitForExpiry(after: 0) == false)
        #expect(await ProviderQuotaCardPresentation.waitForExpiry(after: 61) == false)
    }
}
