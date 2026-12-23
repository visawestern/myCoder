import Observation
import Synchronization
import SwiftUI
import Testing
import MyCoderUI

@MainActor
@Suite("Passive workspace-sidebar visibility")
struct WorkspaceSidebarVisibilityTests {
    @Test("Toggling one visible sidebar does not invalidate the other window")
    func windowsObserveOnlyTheirOwnSidebarVisibility() {
        @Bindable var first = WorkspaceSidebarVisibility()
        @Bindable var second = WorkspaceSidebarVisibility()
        let firstControl = WorkspaceSidebarVisibilityControl(
            visibility: $first.isVisible, visibleColor: .blue, hiddenColor: .gray,
            helpText: "Fixture sidebar A")
        let secondControl = WorkspaceSidebarVisibilityControl(
            visibility: $second.isVisible, visibleColor: .blue, hiddenColor: .gray,
            helpText: "Fixture sidebar B")
        let secondInvalidations = Mutex(0)

        withObservationTracking {
            _ = second.isVisible
        } onChange: {
            secondInvalidations.withLock { $0 += 1 }
        }

        // Invoke the exact handler used by the shared production button.
        // No window mounting, app settings, or simulated mouse input is needed.
        firstControl.toggleVisibility()

        #expect(!first.isVisible)
        #expect(second.isVisible)
        #expect(secondInvalidations.withLock { $0 } == 0)

        // Positive control: the same observer does see its own window.
        secondControl.toggleVisibility()
        #expect(!second.isVisible)
        #expect(secondInvalidations.withLock { $0 } == 1)

        firstControl.toggleVisibility()
        #expect(first.isVisible)
        #expect(!second.isVisible)
    }
}
