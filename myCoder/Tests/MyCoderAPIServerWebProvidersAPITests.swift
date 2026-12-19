import Foundation
import Testing
import MyCoderTestSupport
@testable import myCoder
@testable import MyCoderUI

/// The retired vendor entry points must not start a browser, mutate stored
/// accounts, or forward the request through a different provider.
@MainActor
@Suite("Retired model integrations")
struct RetiredModelAPITests {
    @Test(arguments: [
        "/api/refresh-models", "/api/save-session", "/api/inspect", "/api/discover-models",
        "/api/add-account", "/api/add-vendor", "/api/web-login-check", "/api/open-login",
        "/api/update-provider-url", "/api/set-web-model"
    ])
    func removedVendorCommandIsNotFound(path: String) async {
        let response = await MyCoderAPIServer().routeRequest(method: "POST", path: path, body: "{}")
        #expect(response.hasPrefix("HTTP/1.1 404 "))
    }

    @Test(arguments: ["/api/web-login-status", "/api/inspect"])
    func removedVendorReadIsNotFound(path: String) async {
        let response = await MyCoderAPIServer().routeRequest(method: "GET", path: path, body: "")
        #expect(response.hasPrefix("HTTP/1.1 404 "))
    }
    @Test(arguments: ["/api/send", "/api/send-and-wait", "/api/select"])
    func retiredSelectionDoesNotDispatchOrChangeCurrentChat(path: String) async throws {
        let state = AppState(defaults: TestDefaults("retired-provider-rest"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.selectedProviderID = "chosen-direct"
        state.selectedModel = "unchanged"
        let initialSessions = state.sessions.map(\.id)
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let message = UUID().uuidString
        let request = #"{"providerId":"web:historical","modelId":"legacy","message":"\#(message)","timeoutSec":0}"#
        await confirmation(expectedCount: 0) { submitted in
            let token = NotificationCenter.default.addObserver(
                forName: Notification.Name("apiSendRequested"), object: nil, queue: nil
            ) { note in
                if note.userInfo?["message"] as? String == message { submitted() }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            let response = await server.routeRequest(method: "POST", path: path, body: request)
            #expect(response.contains("no longer supported"))
        }
        #expect(state.selectedProviderID == "chosen-direct")
        #expect(state.selectedModel == "unchanged")
        #expect(state.sessions.map(\.id) == initialSessions)
    }

    @Test(arguments: ["chat.send", "provider.select", "context.compaction.chooseModel"])
    func semanticActionRejectsRetiredProvider(action: String) async {
        let state = AppState(defaults: TestDefaults("retired-provider-action"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.selectedProviderID = "chosen-direct"
        state.selectedModel = "unchanged"
        let initialSessions = state.sessions.map(\.id)
        let token = UUID().uuidString
        let params = ["id": "web:old", "providerId": "web:old", "providerID": "web:old",
                      "message": token, "modelID": token]
        await confirmation(expectedCount: 0) { posted in
            let center = NotificationCenter.default
            let observers = [Notification.Name.apiSendRequested, .apiCompactionControlRequested].map { name in
                center.addObserver(forName: name, object: nil, queue: nil) { note in
                    if (note.userInfo?["message"] as? String) == token || (note.userInfo?["modelID"] as? String) == token { posted() }
                }
            }
            defer { for observer in observers { center.removeObserver(observer) } }
            do {
                _ = try await AppActionRouter.shared.perform(action: action, params: params, appState: state)
                Issue.record("The retired selection must fail before changing state")
            } catch {
                #expect(error.localizedDescription.contains("no longer supported"))
            }
        }
        #expect(state.selectedProviderID == "chosen-direct")
        #expect(state.selectedModel == "unchanged")
        #expect(state.sessions.map(\.id) == initialSessions)
    }

    @Test("Retired internal assignments cannot be added; historical entries remain removable by explicit action")
    func internalModelAssignmentUsesOnlySupportedProviders() async throws {
        let defaults = TestDefaults("internal-retirement")
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.customProviders = [
            CustomProvider(id: "old-custom", name: "Archive", type: .ollama, baseURL: "https://unused.invalid")
        ]
        let store = InternalModelStore(defaults: defaults)
        let router = AppActionRouter(internalModels: { store })
        let existing = InternalModelRef(providerID: "web:saved", modelID: "historical")
        store.add(existing)
        for retired in ["web:historical", "old-custom"] {
            do {
                _ = try await router.perform(action: "internalModel.add",
                    params: ["providerId": retired, "modelId": "new"], appState: state)
                Issue.record("The retired assignment must fail")
            } catch {
                #expect(error.localizedDescription.contains("no longer supported"))
            }
            #expect(store.models == [existing])
            #expect(InternalModelStore(defaults: defaults).models == [existing])
        }
        _ = try await router.perform(action: "internalModel.remove",
            params: ["providerId": existing.providerID, "modelId": existing.modelID], appState: state)
        #expect(InternalModelStore(defaults: defaults).models.isEmpty)
    }

    @Test("A chat with a retired provider cannot silently use the active model")
    func archivedChatDoesNotUseOtherProvider() async {
        let state = AppState(defaults: TestDefaults("retired-chat-rest"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.selectedProviderID = "chosen-direct"
        state.sessions = [ChatSession(id: "archive", modelID: "saved-label", providerID: "web:saved")]
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let response = await server.routeRequest(method: "POST", path: "/api/send",
            body: #"{"chatId":"archive","message":"do not send"}"#)
        #expect(response.contains("no longer supported"))
        #expect(state.sessions.first?.providerID == "web:saved")
        #expect(state.selectedProviderID == "chosen-direct")
    }
}
