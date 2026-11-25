import Foundation
import Testing
@testable import myCoder

/// Ветви `AppState.stopWebGeneration` через DI-шов `webStopHook`:
/// движок не готов → no-op, готов → вызов хука с правильным tabKey.
@MainActor
@Suite("AppState — останов веб-генерации (DI)", .serialized)
struct AppStateWebStopTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "web-stop-\(UUID().uuidString)")!)
    }

    @Test("stopWebGeneration: хук неготов → no-op")
    func stopNotReady() async {
        let state = makeState()
        var called = false
        state.webStopHook = { _ in called = false; return false }
        await state.stopWebGeneration(providerID: "p", projectID: "j", chatID: "c")
        #expect(!called)
    }

    @Test("stopWebGeneration: хук готов → вызван с tabKey")
    func stopReady() async {
        let state = makeState()
        var capturedKey: String?
        state.webStopHook = { key in capturedKey = key; return true }
        await state.stopWebGeneration(providerID: "p", projectID: "j", chatID: "c")
        #expect(capturedKey != nil)
        #expect(capturedKey?.contains("p") == true)
    }
}
