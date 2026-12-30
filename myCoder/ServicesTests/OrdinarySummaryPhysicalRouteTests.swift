import Foundation
import Testing
import MyCoderCore
import MyCoderTestSupport
@testable import MyCoderServices

/// The actual DirectChatClient completion POST seam checks summary URL and body
/// after quota/owner authorization; there are no live provider calls.
@MainActor
@Suite("Ordinary summary exact physical endpoint")
struct OrdinarySummaryPhysicalRouteTests {
    private let goodBase = "http://summary-good.ordinary-h06.mycoder.test/v1"
    private let wrongBase = "http://summary-wrong.ordinary-h06.mycoder.test/v1"

    private final class Wire: DirectChatTransport, Sendable {
        let bodies = SendableBox<[Data]>([])
        let URLs = SendableBox<[String]>([])
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            URLs.mutate { $0.append(url) }
            bodies.mutate { $0.append(body) }
            return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"Synthetic summary"},"finish_reason":"stop"}]}"#.utf8))
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    private struct Fixture: Sendable {
        let scope: OrdinaryCompactionRecovery.Scope
        let body: Data
        let commandID: UUID
        let messages: [DirectChatMessage]
        let parameters: ModelCallParameters
        let permit: OrdinaryCompactionPostPermit
        let physical: OrdinaryPhysicalStreamAttempt
    }

    private func fixture() throws -> Fixture {
        let messages: [DirectChatMessage] = [
            .init(role: "system", content: "Synthetic host summary task, no tools"),
            .init(role: "user", content: "Synthetic historical source data")
        ]
        let parameters = ModelCallParameters(maxTokens: 128)
        let owner = OrdinaryContextOverflowClassifier.Owner(chatID: Data("chat".utf8), turnID: UUID(),
            requestID: UUID(), attemptID: UUID(), routeEpochID: UUID(), providerID: Data("provider".utf8),
            modelID: Data("model".utf8))
        let body = try DirectChatClient.requestBody(model: "model", messages: messages,
            parameters: parameters, stream: false).encoded()
        let scope = OrdinaryCompactionRecovery.Scope(mode: .normal, routeKind: .directOpenAICompatible,
            owner: owner, visitID: UUID(), logicalRequestID: UUID(), historyRevision: Data("source".utf8))
        let command = UUID()
        let permit = OrdinaryCompactionPostPermit(scope: scope, expectedBody: body, currentScope: { scope },
            kind: .summary, commandID: command)
        let endpoint = try #require(URL(string: DirectRequestDispatch.completionURL(goodBase)))
        let physical = OrdinaryPhysicalStreamAttempt(source: scope, expectedBody: body,
            endpoint: Data(endpoint.absoluteString.utf8), permit: permit)
        return .init(scope: scope, body: body, commandID: command, messages: messages,
                     parameters: parameters, permit: permit, physical: physical)
    }

    private func actualPOST(base: String, fixture: Fixture, wire: Wire,
                            defaults: TestDefaults) async throws -> DirectChatResult {
        try await DirectChatClient.send(baseURL: base, apiKey: nil, providerID: "provider",
            model: "model", messages: fixture.messages, parameters: fixture.parameters, tools: nil,
            transport: wire, quotaGate: nil, quotaProviders: [], quotaDefaults: defaults,
            authorizeDispatch: { try fixture.permit.authorize() },
            diagnostics: .init(isEnabled: { false }, log: { _ in }), ordinaryPhysical: fixture.physical)
    }

    @Test func summaryPostsExactlyOnceToBoundURL() async throws {
        let fixture = try fixture()
        let wire = Wire(), defaults = TestDefaults("ordinary-summary-url-good")
        defer { defaults.removeDomain() }
        let result = try await actualPOST(base: goodBase, fixture: fixture, wire: wire, defaults: defaults)
        #expect(result.content == "Synthetic summary")
        #expect(result.wireEvidence == .cleanTerminal)
        #expect(result.finishReason == "stop")
        #expect(wire.URLs.value == [goodBase + "/chat/completions"])
        #expect(wire.bodies.value == [fixture.body])
        #expect(fixture.physical.wasClaimed && fixture.permit.wasClaimed)
        let response = try #require(fixture.physical.verifiedResponse)
        #expect(response.terminal.kind == .textStop)
        #expect(response == fixture.permit.physicalResponse)
        let claim = try #require(fixture.permit.physicalClaim)
        #expect(claim.owner == fixture.scope.owner && claim.kind == .summary)
        #expect(claim.commandID == fixture.commandID)
        #expect(claim.bodyBytes == fixture.body.count)
        #expect(claim.bodyDigest == OrdinaryCompactionPhysicalEvidence.digest(fixture.body))
        do {
            _ = try await actualPOST(base: goodBase, fixture: fixture, wire: wire, defaults: defaults)
            Issue.record("A claimed summary permitted a second real POST")
        } catch {}
        #expect(wire.bodies.value.count == 1)
    }

    @Test("Late host refusal at the exact physical claim consumes no request or permit")
    func lateHostAuthorizationDoesNotClaim() throws {
        let fixture = try fixture()
        let endpoint = try #require(URL(string: DirectRequestDispatch.completionURL(goodBase)))
        try fixture.permit.authorize()
        #expect(throws: DirectRouteInvalidated.self) {
            try fixture.physical.claim(actualBody: fixture.body, url: endpoint,
                                       authorizeDispatch: { throw DirectRouteInvalidated() })
        }
        #expect(!fixture.physical.wasClaimed && !fixture.permit.wasClaimed)
        #expect(fixture.permit.physicalClaim == nil && fixture.physical.verifiedResponse == nil)
    }

    @Test func sameBodyOnWrongURLIsDeniedAndCannotBeRetriedWithSamePermit() async throws {
        let fixture = try fixture()
        let wire = Wire(), defaults = TestDefaults("ordinary-summary-url-wrong")
        defer { defaults.removeDomain() }
        do {
            _ = try await actualPOST(base: wrongBase, fixture: fixture, wire: wire, defaults: defaults)
            Issue.record("Same body sent to an unbound summary endpoint")
        } catch let error {
            #expect(error is OrdinaryCompactionInterrupted)
        }
        #expect(wire.URLs.value.isEmpty && wire.bodies.value.isEmpty)
        #expect(!fixture.physical.wasClaimed && !fixture.permit.wasClaimed)
        #expect(fixture.permit.physicalClaim == nil && fixture.permit.physicalResponse == nil)
        #expect(throws: OrdinaryCompactionPostPermit.PermitFailure.revoked) {
            try fixture.permit.authorize()
        }
        do {
            _ = try await actualPOST(base: goodBase, fixture: fixture, wire: wire, defaults: defaults)
            Issue.record("Wrong-route admission was reusable")
        } catch {}
        #expect(wire.URLs.value.isEmpty && wire.bodies.value.isEmpty)
    }
}
