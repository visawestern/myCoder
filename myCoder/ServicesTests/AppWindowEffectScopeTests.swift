import Testing
@testable import MyCoderServices

@MainActor
@Suite("Windowless fixture stays task-local")
struct AppWindowEffectScopeTests {
    @Test("A fixture declines ambient windows without disabling an interleaved sibling")
    func isolatedWindowLookup() async {
        let (entered, signalEntry) = AsyncStream<Void>.makeStream()
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        var lookups: [String] = []
        // Standalone positive control, with no OS surface or window side effect.
        func syntheticWindow(for label: String) -> String? {
            guard AppWindowEffectScope.allowsLiveWindows else { return nil }
            lookups.append(label)
            return "sibling-marker"
        }
        let guarded = Task { @MainActor in
            await AppWindowEffectScope.withoutLiveWindows {
                let before = syntheticWindow(for: "guarded-before")
                signalEntry.yield(())
                for await _ in release { break }
                return (before, syntheticWindow(for: "guarded-after"))
            }
        }

        var arrival = entered.makeAsyncIterator()
        _ = await arrival.next()
        let sibling = syntheticWindow(for: "sibling")
        signalRelease.yield(())
        let (before, after) = await guarded.value
        #expect(before == nil)
        #expect(after == nil)
        #expect(sibling == "sibling-marker")
        #expect(syntheticWindow(for: "after-scope") == "sibling-marker")
        #expect(lookups == ["sibling", "after-scope"])
        signalEntry.finish()
        signalRelease.finish()
    }
}
