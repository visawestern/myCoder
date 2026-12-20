import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI

@MainActor
@Suite("3.1 · API dispatch to a single receiver")
struct HeadlessAPISendTests {
    @Test func onlyOnePanelInTheCorrectEnvironmentCanClaim() {
        let owner = BrowserAPIHarness.makeAppState()
        let other = BrowserAPIHarness.makeAppState()
        let claim = APISendClaim(owner)
        #expect(!claim.take(other))
        #expect(claim.take(owner))
        #expect(!claim.take(owner))
    }

    @Test func unsupportedProviderDoesNotPretendToSend() async throws {
        let state = BrowserAPIHarness.makeAppState()
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let reply = await server.handleSend(body: #"{"providerId":"missing","message":"hi","headless":true}"#)
        let json = BrowserAPIHarness.json(reply)
        #expect(json["error"] as? String == MyCoderAPIServer.APISendRefusal.unsupported.rawValue)
        #expect(json["status"] == nil)
    }

    @Test func unmountedPanelDispatchesExactlyOneCancellableTurn() async throws {
        let state = BrowserAPIHarness.makeAppState()
        let id = "api-test-" + UUID().uuidString
        state.customProviders = [
            CustomProvider(id: id, name: "Local", type: .openAI,
                           baseURL: "http://127.0.0.1/v1", isEnabled: true, models: ["sample"])
        ]
        let service = state.environment.headlessTurns
        let target = try MyCoderAPIServer.dispatchAPISend(
            appState: state, providerId: id, modelId: "sample", chatId: nil, message: "probe").get()
        // No suspension before Stop, so the task never gets to the network.
        #expect(service.isRunning(target.chatID))
        let other = state.createStandaloneSession(title: "Other")
        state.selectedSession = other
        let duplicate = MyCoderAPIServer.dispatchAPISend(
            appState: state, providerId: id, modelId: "other", chatId: target.chatID,
            message: "duplicate", headless: true)
        guard case .failure(.busy) = duplicate else {
            service.stop(target.chatID)
            Issue.record("A second sender should be refused")
            return
        }
        #expect(state.selectedSession?.id == other.id)
        #expect(state.selectedModel != "other")
        #expect(service.stop(target.chatID))
        let receipt = try #require(target.receipt)
        for _ in 0..<100 where service.isRunning(target.chatID) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let messages = state.databaseBridge.loadMessages(sessionId: target.chatID)
        #expect(messages.map(\.content) == ["probe", "Turn cancelled"])
        #expect(messages.last?.id == receipt.assistantID)
        #expect(state.environment.turnPhases.phase(for: target.chatID) == .cancelled)
    }
}
