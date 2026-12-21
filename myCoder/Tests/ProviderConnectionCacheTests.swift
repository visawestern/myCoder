import Foundation
import Observation
import Synchronization
import Testing
import MyCoderCore
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("Provider connectivity cache")
struct ProviderConnectionCacheTests {
    @Test("Unchanged selected lookup is cached; probe, selection and expiry invalidate it")
    func cacheKeyAndExpiry() {
        let status = ProviderStatusState()
        let start = Date(timeIntervalSince1970: 100)
        var resolutions: [Bool?] = []
        func resolve(_ remembered: Bool?) -> Bool {
            resolutions.append(remembered)
            return remembered ?? false
        }

        status.connectivity = ["selected": false]
        #expect(!status.connectionStatus(for: "selected", now: start, resolve: resolve))
        status.connectivity["different"] = true
        #expect(!status.connectionStatus(for: "selected", now: start + 1, resolve: resolve))
        #expect(resolutions == [false])

        status.connectivity["selected"] = true
        #expect(status.connectionStatus(for: "selected", now: start + 2, resolve: resolve))
        #expect(status.connectionStatus(for: "different", now: start + 3, resolve: resolve))
        #expect(status.connectionStatus(for: "different", now: start + 7, resolve: resolve))
        #expect(resolutions == [false, true, true])
        #expect(status.connectionStatus(for: "different", now: start + 8, resolve: resolve))
        #expect(resolutions == [false, true, true, true])

        status.connectivity.removeValue(forKey: "different")
        #expect(!status.connectionStatus(for: "different", now: start + 9, resolve: resolve))
        #expect(resolutions == [false, true, true, true, nil])
        status.invalidateConnectionCache()
        #expect(!status.connectionStatus(for: "different", now: start + 10, resolve: resolve))
        #expect(resolutions == [false, true, true, true, nil, nil])
    }

    @Test("A warm lookup is observed and the next read returns the changed probe result")
    func observedWarmLookup() {
        let status = ProviderStatusState()
        let duplicateWindow = ProviderStatusState()
        let observer = Mutex(0)
        let start = Date(timeIntervalSince1970: 100)
        status.connectivity["same"] = false
        _ = status.connectionStatus(for: "same", now: start) { $0 ?? false }

        let warm = withObservationTracking {
            status.connectionStatus(for: "same", now: start + 1) { $0 ?? false }
        } onChange: {
            observer.withLock { $0 += 1 }
        }
        #expect(!warm)
        duplicateWindow.connectivity["same"] = true
        #expect(observer.withLock { $0 } == 0)

        status.connectivity["same"] = true
        #expect(observer.withLock { $0 } == 1)
        #expect(status.connectionStatus(for: "same", now: start + 2) { $0 ?? false })
    }

    @Test("The selected provider reports changed credential readiness before cache expiry")
    func customConfigurationInvalidatesWarmReadiness() {
        let state = AppState(defaults: TestDefaults("provider-ready-custom"))
        let provider = CustomProvider(id: "fixture", name: "Fixture", type: .openAI,
                                      baseURL: "https://readiness.invalid/v1")
        state.customProviders = [provider]
        state.selectedProviderID = provider.id
        #expect(!state.selectedProviderConnected)

        state.customProviders[0].apiKey = "synthetic-fixture-only"
        #expect(state.selectedProviderConnected)
        state.customProviders[0].apiKey = "   "
        #expect(!state.selectedProviderConnected)
        state.customProviders[0].requiresAPIKey = false
        #expect(state.selectedProviderConnected)
    }

    @Test("A saved local enable switch invalidates readiness for the same selection")
    func localConfigurationInvalidatesWarmReadiness() {
        let defaults = TestDefaults("provider-ready-local")
        let local = LocalProviderConfig(id: "fixture", kind: .strata, isEnabled: false)
        LocalProviderLogic.save([local], defaults: defaults)
        let state = AppState(defaults: defaults)
        state.selectedProviderID = local.id
        #expect(!state.selectedProviderConnected)

        LocalProviderLogic.setEnabled(id: local.id, isEnabled: true, defaults: defaults)
        #expect(state.selectedProviderConnected)
        LocalProviderLogic.setEnabled(id: local.id, isEnabled: false, defaults: defaults)
        #expect(!state.selectedProviderConnected)
    }
}
