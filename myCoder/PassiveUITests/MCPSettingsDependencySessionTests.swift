import Foundation
import Testing
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Window-owned MCP dependency batches", .timeLimit(.minutes(1)))
struct MCPSettingsDependencySessionTests {
    @Test func cancelledTabSharesItsInFlightBatchWithReopenedTab() async {
        let session = MCPSettingsDependencySession()
        let home = URL(fileURLWithPath: "/fixture/mcp-home")
        let probe = DependencyBatchProbe()
        let first = Task {
            await session.results(home: home, requirements: ["node", "python", "node"]) {
                await probe.run($0)
            }
        }
        await probe.waitForStart()
        first.cancel()

        var secondEntered = false
        let second = Task {
            secondEntered = true
            return await session.results(home: home, requirements: ["python", "node"]) {
                await probe.run($0)
            }
        }
        while !secondEntered { await Task.yield() }
        await probe.release()

        let cancelled = await first.value
        let reopened = await second.value
        let cached = await session.results(home: home, requirements: ["node", "python"]) {
            await probe.run($0)
        }
        let calls = await probe.calls
        #expect(cancelled == nil)
        #expect(reopened?.keys.sorted() == ["node", "python"])
        #expect(reopened == cached)
        #expect(calls == [["node", "python"]])
    }

    @Test func oldScopeCannotPublishAfterRoundTripToSameHome() async {
        let session = MCPSettingsDependencySession()
        let home = URL(fileURLWithPath: "/fixture/mcp-home-A")
        let otherHome = URL(fileURLWithPath: "/fixture/mcp-home-B")
        let oldProbe = DependencyBatchProbe()
        let newProbe = DependencyBatchProbe()
        await newProbe.release()
        let old = Task {
            await session.results(home: home, requirements: ["node"]) {
                await oldProbe.run($0)
            }
        }
        await oldProbe.waitForStart()

        let other = await session.results(home: otherHome, requirements: ["node"]) {
            await newProbe.run($0)
        }
        let current = await session.results(home: home, requirements: ["node"]) {
            await newProbe.run($0)
        }
        await oldProbe.release()

        let stale = await old.value
        let oldCalls = await oldProbe.calls
        let newCalls = await newProbe.calls
        #expect(other?["node"] != nil)
        #expect(current?["node"] != nil)
        #expect(stale == nil)
        #expect(oldCalls == [["node"]])
        #expect(newCalls == [["node"], ["node"]])
    }
}

/// A cancellable caller can disappear while this fake batch is suspended.
/// The fake deliberately completes even after cancellation to test stale publication.
private actor DependencyBatchProbe {
    private(set) var calls: [[String]] = []
    private var isReleased = false
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// - Input: Unique fixture IDs.
    /// - Output: Synthetic results, with no reads, processes or transport.
    /// - What: Keep the batch in flight until the test releases it.
    /// - Dependencies: Actor-owned continuations.
    func run(_ names: [String]) async -> MCPSettingsDependencySession.Results {
        calls.append(names)
        arrivals.forEach { $0.resume() }
        arrivals.removeAll()
        if !isReleased {
            await withCheckedContinuation { waiters.append($0) }
        }
        return Dictionary(uniqueKeysWithValues: names.map {
            ($0, AgentDependencyResolver.CheckResult(requirement: $0, kind: .runtime(binary: $0, constraint: nil),
                                                     isSatisfied: true, detail: $0))
        })
    }

    /// - Input: None.
    /// - Output: Returns after the first fake probe begins.
    /// - What: Synchronize a cancellation with an in-flight result.
    /// - Dependencies: Actor-owned arrival continuation.
    func waitForStart() async {
        if calls.isEmpty {
            await withCheckedContinuation { arrivals.append($0) }
        }
    }

    /// - Input: None.
    /// - Output: All pending fake probes may finish.
    /// - What: Open the barrier for present and future calls.
    /// - Dependencies: Actor-owned waiters.
    func release() {
        isReleased = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
