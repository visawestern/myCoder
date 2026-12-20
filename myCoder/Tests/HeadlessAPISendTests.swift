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
}
