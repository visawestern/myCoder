import Observation
import Synchronization
import Testing
import MyCoderUI

@MainActor
@Suite("Passive workspace-sidebar visibility")
struct WorkspaceSidebarVisibilityTests {
    @Test("Toggling one visible sidebar does not invalidate the other window")
    func windowsObserveOnlyTheirOwnSidebarVisibility() {
        let first = WorkspaceSidebarVisibility()
        let second = WorkspaceSidebarVisibility()
        let secondInvalidations = Mutex(0)

        withObservationTracking {
            _ = second.isVisible
        } onChange: {
            secondInvalidations.withLock { $0 += 1 }
        }

        first.isVisible.toggle()

        #expect(!first.isVisible)
        #expect(second.isVisible)
        #expect(secondInvalidations.withLock { $0 } == 0)

        // Positive control: the same observer does see its own window.
        second.isVisible.toggle()
        #expect(!second.isVisible)
        #expect(secondInvalidations.withLock { $0 } == 1)

        first.isVisible.toggle()
        #expect(first.isVisible)
        #expect(!second.isVisible)
    }
}
