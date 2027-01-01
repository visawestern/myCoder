import Synchronization
import Testing
@testable import MyCoderServices

@Suite("Initial palette owner")
struct InitialThemePaletteOwnerTests {
    @Test("Explicit setter seeds the palette without calling its fallback")
    func seedDoesNotReadFallback() {
        let calls = Mutex(0)
        let owner = InitialThemePaletteOwner {
            calls.withLock { $0 += 1 }
            return .paper
        }
        owner.set(.dark)
        #expect(owner.value == .dark)
        owner.set(.circuit)
        #expect(owner.value == .circuit)
        #expect(calls.withLock { $0 } == 0)
    }

    @Test("The original default first read resolves once and subsequent owner changes remain explicit")
    func unseededReadResolvesOnce() {
        let calls = Mutex(0)
        let owner = InitialThemePaletteOwner {
            calls.withLock { $0 += 1 }
            return .paper
        }
        #expect(owner.value == .paper)
        #expect(owner.value == .paper)
        #expect(calls.withLock { $0 } == 1)
        owner.set(.lightGlass)
        #expect(owner.value == .lightGlass)
        #expect(calls.withLock { $0 } == 1)
    }
}
