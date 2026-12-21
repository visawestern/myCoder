import Foundation
import Observation
import Synchronization
import Testing

@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Internal model settings onboarding", .timeLimit(.minutes(1)))
struct InternalModelOnboardingTests {
    private final class Changes: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    private let fixture = InternalModelRef(providerID: "onboarding-fixture", modelID: "no-network")

    private func makeState(_ mode: ContextMode) -> AppState {
        let defaults = TestDefaults("internal-model-onboarding")
        // A restored choice is still saved even if its last worker was removed.
        defaults.set(mode.rawValue, forKey: ContextMode.storageKey)
        return AppState(defaults: defaults)
    }

    @Test("Only a mode without its required assigned model shows the real notice labels",
          arguments: ContextMode.allCases, [false, true])
    func noticeIsVisibleInTheRequiredModes(mode: ContextMode, assigned: Bool) {
        let state = makeState(mode)
        if assigned { state.environment.internalModels.add(fixture) }

        let notice = state.internalModelOnboardingNotice
        if mode != .normal && !assigned {
            #expect(notice?.title == .locPlannerNoInternalModelTitle)
            #expect(notice?.message == .locPlannerNoInternalModelBody)
            #expect(notice?.action == .locAddInternalModel)
        } else {
            #expect(notice == nil)
        }
        #expect(state.contextMode == mode)
    }

    @Test("Assignments invalidate only the reader of the owning model store")
    func owningModelChangesRecomputeNotice() {
        let owner = makeState(.pointContext)
        let other = makeState(.pointContext)
        let shown = Changes()
        let present = withObservationTracking {
            owner.internalModelOnboardingNotice != nil
        } onChange: {
            shown.count.withLock { $0 += 1 }
        }
        #expect(present)

        other.environment.internalModels.add(fixture)
        #expect(shown.value == 0)
        #expect(owner.internalModelOnboardingNotice != nil)

        owner.environment.internalModels.add(fixture)
        #expect(shown.value == 1)
        let hidden = Changes()
        let stillPresent = withObservationTracking {
            owner.internalModelOnboardingNotice != nil
        } onChange: {
            hidden.count.withLock { $0 += 1 }
        }
        #expect(!stillPresent)
        owner.environment.internalModels.remove(fixture)
        #expect(hidden.value == 1)
        #expect(owner.internalModelOnboardingNotice != nil)
    }

    @Test("One action opens providers without changing model assignment or context")
    func actionOpensProviders() {
        let state = makeState(.orchestrator)
        state.settingsTab = .agent
        #expect(!state.showSettings)
        state.openInternalModelProviderSettings()
        #expect(state.showSettings)
        #expect(state.settingsTab == .providers)
        #expect(state.contextMode == .orchestrator)
        #expect(state.environment.internalModels.models.isEmpty)
    }
}
