import Testing
import Foundation
import MyCoderTestSupport
@testable import myCoder
@testable import MyCoderUI

/// Round 29 R4: the af0ef4d SIGSEGV fix moved @Published mutations into a
/// fire-and-forget `DispatchQueue.main.async`, but kept building the HTTP
/// response from values captured BEFORE that block runs — so `/api/send`
/// answered with the STALE chatId/providerId/modelId (for a brand-new chat:
/// empty or the previously selected session). The response must reflect the
/// post-mutation state, so target resolution is extracted into one MainActor
/// function whose result IS what the response reports.
@MainActor
@Suite("Round 29 R4 — API send target resolution matches the response")
struct MyCoderAPIServerSendResolutionTests {

    @MainActor
    @Test("new chat request resolves to the freshly created session id")
    func newChatResolvesToCreatedSession() {
        let appState = AppState()
        let before = appState.sessions.count

        let resolved = MyCoderAPIServer.resolveSendTargets(
            appState: appState, providerId: nil, modelId: nil, chatId: nil)

        #expect(!resolved.chatID.isEmpty, "a created session id must be returned, not \"\"")
        #expect(resolved.chatID == appState.selectedSession?.id,
                "response chatId must equal the selected session")
        #expect(appState.sessions.count == before + 1, "exactly one API Chat session is created")
        #expect(appState.sessions.contains { $0.id == resolved.chatID })
    }

    @MainActor
    @Test("existing chatId selects that session and echoes its id")
    func existingChatSelected() {
        let appState = AppState()
        let session = ChatSession(id: "fixed-chat-id", title: "T",
                                  directory: FileManager.default.temporaryDirectory.path,
                                  branch: nil)
        appState.upsertSession(session)

        let resolved = MyCoderAPIServer.resolveSendTargets(
            appState: appState, providerId: nil, modelId: nil, chatId: "fixed-chat-id")

        #expect(resolved.chatID == "fixed-chat-id")
        #expect(appState.selectedSession?.id == "fixed-chat-id")
        #expect(appState.sessions.count == 1, "no duplicate session may be created")
    }

    @MainActor
    @Test("provider selection is applied before resolution reads it back")
    func selectionAppliedBeforeReadback() {
        let appState = AppState(defaults: TestDefaults("direct-send-selection"))
        // selectProvider stores the id as-is; selectModel only accepts models
        // known for the provider, so resolution must report the state AFTER
        // applying the request — provider echoed, model left unchanged when
        // the requested one is not available.
        let resolved = MyCoderAPIServer.resolveSendTargets(
            appState: appState, providerId: "direct-fixture", modelId: "k2", chatId: nil)

        #expect(resolved.providerID == "direct-fixture",
                "providerId in the response must be the requested one, got \(resolved.providerID)")
        #expect(appState.selectedProviderID == "direct-fixture")
    }

    @Test("A named or new API target does not overwrite the previously open chat",
          arguments: [true, false], [true, false])
    func apiSelectionsBelongToTarget(previousIsRetired: Bool, useExistingTarget: Bool) async throws {
        let defaults = TestDefaults("api-selection-scope")
        defaults.set("explicit-preference", forKey: "com.mycoder.preferredProviderID")
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let direct = "target-direct"
        let targetModel = "target-requested-model"
        state.serverProviders = [
            MimoProviderResponse(id: direct, name: "Direct", models: [
                "target-before": MimoProviderModel(id: "target-before"),
                targetModel: MimoProviderModel(id: targetModel)
            ])
        ]
        state.selectedProviderID = previousIsRetired ? "web:historic" : "previous-direct"
        state.selectedModel = "previous-model"
        let previous = state.createStandaloneSession(title: "Previous")
        state.selectedProviderID = direct
        state.selectedModel = "target-before"
        let named = useExistingTarget ? state.createStandaloneSession(title: "Target") : nil
        state.selectedSession = previous
        state.selectedProviderID = try #require(previous.providerID)
        state.selectedModel = try #require(previous.modelID)

        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        var request = ["providerId": direct, "modelId": targetModel, "message": UUID().uuidString]
        if let named { request["chatId"] = named.id }
        let body = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let response = await server.routeRequest(method: "POST", path: "/api/send", body: body)
        let responseBody = try #require(response.components(separatedBy: "\r\n\r\n").last)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(responseBody.utf8)) as? [String: String])
        let targetID = try #require(payload["chatId"])
        #expect(payload["status"] == "sent")
        #expect(payload["providerId"] == direct)
        #expect(payload["modelId"] == targetModel)
        #expect(targetID != previous.id)
        if let named { #expect(targetID == named.id) }
        #expect(state.sessions.count == 2)

        let persisted = state.databaseBridge.loadStandaloneSessions()
        for rows in [state.sessions, persisted] {
            let stillPrevious = try #require(rows.first { $0.id == previous.id })
            let actualTarget = try #require(rows.first { $0.id == targetID })
            #expect(stillPrevious.providerID == previous.providerID)
            #expect(stillPrevious.modelID == previous.modelID)
            #expect(actualTarget.providerID == direct)
            #expect(actualTarget.modelID == targetModel)
        }
        #expect(defaults.string(forKey: "com.mycoder.preferredProviderID") == "explicit-preference")
    }

    @Test("A named Direct chat inherits its own saved selection, not the archived chat on screen")
    func apiNamedChatUsesItsSavedSelection() async throws {
        let state = AppState(defaults: TestDefaults("api-stored-selection"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.selectedProviderID = "web:old"
        state.selectedModel = "old-model"
        let archive = state.createStandaloneSession(title: "Archive")
        state.selectedProviderID = "saved-direct"
        state.selectedModel = "saved-model"
        let direct = state.createStandaloneSession(title: "Direct")
        state.selectedSession = archive
        state.selectedProviderID = "web:old"
        state.selectedModel = "old-model"
        // Exercise materialization of a known, saved standalone chat.
        state.sessions.removeAll { $0.id == direct.id }
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let request = #"{"chatId":"\#(direct.id)","message":"offline"}"#
        let response = await server.routeRequest(method: "POST", path: "/api/send", body: request)
        #expect(response.contains(direct.id))
        #expect(response.contains("saved-direct"))
        #expect(response.contains("saved-model"))
        #expect(state.selectedSession?.id == direct.id)
        #expect(state.databaseBridge.loadStandaloneSessions().first { $0.id == archive.id }?.providerID == "web:old")
    }

    @Test("A missing target or a read-only child refuses before selecting a different chat",
          arguments: ["missing", "child"])
    func apiRefusedTargetDoesNotMutate(requestedID: String) async {
        let state = AppState(defaults: TestDefaults("api-target-refusal"), databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.selectedProviderID = "original"
        state.selectedModel = "model"
        let active = state.createStandaloneSession(title: "Active")
        let child = ChatSession(id: "child", modelID: "child-model", providerID: "child-provider", parentSessionID: active.id)
        state.sessions.append(child)
        state.selectedSession = active
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let request = #"{"chatId":"\#(requestedID)","providerId":"new","message":"offline"}"#
        let response = await server.routeRequest(method: "POST", path: "/api/send", body: request)
        #expect(response.contains(requestedID == "child" ? "read-only" : "Target chat was not found"))
        #expect(state.selectedProviderID == "original")
        #expect(state.selectedSession?.id == active.id)
        #expect(state.sessions.map(\.id) == [active.id, child.id])
        #expect(state.databaseBridge.loadStandaloneSessions().first?.providerID == "original")
    }
}
