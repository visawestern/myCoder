import Testing
import MyCoderCore

@MainActor
@Suite("Window commands match registered identities")
struct WindowContextRegistryTests {
    private final class FakeWindow {}
    private final class WeakProbe<Value: AnyObject> {
        weak var value: Value?
        init(_ value: Value?) { self.value = value }
    }
    private final class State {
        var commandCount = 0
    }

    @Test func commandsUseTheCurrentWindowWithoutFallback() {
        let registry = WindowContextRegistry<FakeWindow, State>()
        let first = FakeWindow()
        let second = FakeWindow()
        let foreign = FakeWindow()
        let a = State()
        let b = State()
        _ = registry.register(window: first, state: a)
        _ = registry.register(window: second, state: b)

        for key in [first, second, foreign, nil, first] {
            registry.state(for: key)?.commandCount += 1
        }
        #expect(a.commandCount == 2)
        #expect(b.commandCount == 1)
        #expect(registry.state(for: foreign) == nil)
        #expect(registry.state(for: nil) == nil)
    }

    @Test func staleTeardownCannotRemoveTheReplacement() {
        let registry = WindowContextRegistry<FakeWindow, State>()
        let window = FakeWindow()
        let former = State()
        let replacement = State()
        let old = registry.register(window: window, state: former)
        let current = registry.register(window: window, state: replacement)
        let unrelated = WindowContextRegistry<FakeWindow, State>()
            .register(window: window, state: former)
        registry.unregister(old)
        registry.unregister(unrelated)
        #expect(registry.state(for: window) === replacement)
        #expect(registry.liveStates().first === replacement)

        registry.unregister(current)
        #expect(registry.state(for: window) == nil)
        #expect(registry.liveStates().isEmpty)
    }

    @Test func onlyTheExactLeaseCanClaimAReopenEvenWhenMountsShareState() {
        let registry = WindowContextRegistry<FakeWindow, State>()
        let window = FakeWindow()
        let shared = State()
        let old = registry.register(window: window, state: shared)
        let current = registry.register(window: window, state: shared)

        // The old and new view have the same AppState; ownership cannot be
        // recovered by comparing state identity in both close callbacks.
        #expect(!registry.unregister(old))
        #expect(registry.state(for: window) === shared)
        #expect(registry.unregister(current))
        #expect(registry.state(for: window) == nil)
        #expect(!registry.unregister(old))
        #expect(!registry.unregister(current))

        let reopened = registry.register(window: window, state: shared)
        #expect(!registry.unregister(current))
        #expect(registry.state(for: window) === shared)
        #expect(registry.unregister(reopened))
    }

    @Test func aClosedLeaseRenewsOnlyItsExactWindowAndOwner() throws {
        let registry = WindowContextRegistry<FakeWindow, State>()
        let window = FakeWindow()
        let foreignWindow = FakeWindow()
        let state = State()
        let other = State()
        let initial = registry.register(window: window, state: state)
        #expect(registry.resumeAfterClose(initial, window: window, state: state) == nil)
        #expect(registry.suspendForReopen(initial))
        #expect(!registry.suspendForReopen(initial))
        #expect(registry.state(for: window) == nil)
        #expect(registry.liveStates().isEmpty)
        #expect(registry.resumeAfterClose(initial, window: foreignWindow, state: state) == nil)
        #expect(registry.resumeAfterClose(initial, window: window, state: other) == nil)
        let reopened = try #require(registry.resumeAfterClose(initial, window: window, state: state))
        #expect(!registry.unregister(initial))
        #expect(registry.state(for: window) === state)
        #expect(registry.unregister(reopened))
    }

    @Test func evenATemporaryReplacementRevokesAnOlderCloseReceipt() {
        let registry = WindowContextRegistry<FakeWindow, State>()
        let window = FakeWindow()
        let state = State()
        let first = registry.register(window: window, state: state)
        #expect(registry.suspendForReopen(first))
        let replacement = registry.register(window: window, state: state)
        #expect(registry.unregister(replacement))
        #expect(registry.state(for: window) == nil)
        #expect(registry.resumeAfterClose(first, window: window, state: state) == nil)
        #expect(registry.liveStates().isEmpty)
    }

    @Test func aRegistryDoesNotRetainWindowsOrStateAndDeduplicatesOwners() throws {
        let registry = WindowContextRegistry<FakeWindow, State>()
        var first: FakeWindow? = FakeWindow()
        let second = FakeWindow()
        let third = FakeWindow()
        let shared = State()
        var temporary: State? = State()
        let observedWindow = WeakProbe(first)
        let observedState = WeakProbe(temporary)
        _ = registry.register(window: try #require(first), state: shared)
        _ = registry.register(window: second, state: shared)
        _ = registry.register(window: third, state: try #require(temporary))
        #expect(registry.liveStates().count == 2)
        first = nil
        temporary = nil
        #expect(observedWindow.value == nil)
        #expect(observedState.value == nil)
        #expect(registry.state(for: third) == nil)
        #expect(registry.liveStates().count == 1)
        #expect(registry.state(for: second) === shared)
    }
}
