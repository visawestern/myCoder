import Testing
import MyCoderTestSupport

@Suite("TestDefaults async caller isolation")
struct TestDefaultsActorBoundaryTests {
    private final class Notes {
        var texts: [String] = []
    }

    @MainActor
    @Test("Preserves the caller's isolated values across suspension")
    func preservesCallerIsolation() async throws {
        let notes = Notes()
        let (same, name) = await withTestDefaults("caller-isolation") { defaults in
            await Task.yield()
            MainActor.preconditionIsolated()
            defaults.set("in scope", forKey: "value")
            notes.texts.append(defaults.string(forKey: "value") ?? "")
            return (notes, defaults.suiteName)
        }
        #expect(same === notes)
        #expect(notes.texts == ["in scope"])
        #expect(!TestDefaults.domainHasData(name))
        #expect(!TestDefaults.liveSuiteNames.contains(name))
    }
}
