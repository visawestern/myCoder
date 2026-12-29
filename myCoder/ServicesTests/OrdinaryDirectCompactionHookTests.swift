import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Only the installed exact normal direct route replaces legacy automatic compaction")
struct OrdinaryDirectCompactionHookTests {
    private typealias Gate = OrdinaryCompactionLegacyGate
    private typealias Hook = OrdinaryDirectCompactionHook
    private typealias Recovery = OrdinaryCompactionRecovery
    private typealias Summary = OrdinaryCompactionSummary
    private typealias Policy = OrdinaryEstimatedCompactionFallback
    private typealias Classifier = OrdinaryContextOverflowClassifier

    private let session = Data("chat-A".utf8)
    private let provider = Data("qa-provider".utf8)
    private let model = Data("qa-model".utf8)
    private let endpoint = Data("http://127.0.0.1:50000/v1".utf8)
    private let visit = UUID()
    private let epoch = UUID()
    private let turn = UUID()
    private let request = UUID()
    private let attempt = UUID()

    private func capture(mode: ContextMode = .normal, route: Gate.RouteKind = .directOpenAICompatible,
                         perRole: Bool = false, session: Data? = nil, provider: Data? = nil,
                         model: Data? = nil, endpoint: Data? = nil, visit: UUID? = nil,
                         epoch: UUID? = nil) -> Gate.Capture {
        .init(mode: mode, routeKind: route, perRoleRouting: perRole, sessionID: session ?? self.session,
              providerID: provider ?? self.provider, modelID: model ?? self.model, endpoint: endpoint ?? self.endpoint,
              visitID: visit ?? self.visit, routeEpochID: epoch ?? self.epoch)
    }

    private func admission(captured: Gate.Capture? = nil, current: Gate.Capture? = nil,
                           path: Gate.RuntimePath? = nil) -> Gate.Admission {
        let actual = captured ?? capture()
        return .init(captured: actual, current: current ?? actual,
                     path: path ?? .fullHistoryWithBoundedRecovery(actual))
    }

    private struct Fixture {
        let scope: Recovery.Scope
        let body: Data
        let layout: Policy.Layout
    }

    private func fixture() throws -> Fixture {
        let owner = Classifier.Owner(chatID: session, turnID: turn, requestID: request, attemptID: attempt,
                                     routeEpochID: epoch, providerID: provider, modelID: model)
        let scope = Recovery.Scope(mode: .normal, routeKind: .directOpenAICompatible, owner: owner,
            visitID: visit, logicalRequestID: UUID(), historyRevision: Data("full-history-v1".utf8))
        let messages = [
            DirectChatMessage(role: "system", content: "ordinary"),
            DirectChatMessage(role: "user", content: "past question"),
            DirectChatMessage(role: "assistant", content: String(repeating: "past actual result ", count: 100)),
            DirectChatMessage(role: "user", content: "latest question"),
            DirectChatMessage(role: "assistant", content: "latest answer"),
            DirectChatMessage(role: "user", content: "live question")
        ]
        let body = try DirectChatClient.requestBody(model: "qa-model", messages: messages,
                                                    parameters: .init(maxTokens: 128), stream: true).encoded()
        let layout = Policy.Layout(leadingMessageCount: 1, priorGroups: [
            .init(id: Data("old".utf8), messageCount: 2, state: .completed),
            .init(id: Data("latest".utf8), messageCount: 2, state: .completed)
        ], trailingMessageCount: 1)
        return Fixture(scope: scope, body: body, layout: layout)
    }

    private func observation(_ fixture: Fixture, status: Int = 400,
                             body: String = #"{"error":{"code":"context_length_exceeded"}}"#)
        -> Classifier.Observation {
        .httpResponse(.init(owner: fixture.scope.owner, api: .openAICompatibleChatCompletions,
                             status: status, body: .complete(Data(body.utf8)), payloadState: .noAcceptedModelPayload))
    }

    private func failed(_ fixture: Fixture, observation: Classifier.Observation,
                        postedBody: Data? = nil, owner: Classifier.Owner? = nil) -> Hook.Invocation {
        .failedPost(.init(owner: owner ?? fixture.scope.owner, postedBody: postedBody ?? fixture.body,
                          observation: observation))
    }

    @MainActor
    private final class CaptureTransport {
        var current: Recovery.Scope?
        var summaryPosts: [Data] = []
        var retryPosts: [Data] = []

        init(_ fixture: Fixture) { current = fixture.scope }

        func advance(_ old: Recovery.Scope, _ next: Recovery.Scope) -> Bool {
            guard current == old else { return false }
            current = next
            return true
        }

        private static func verifiedFixtureTerminal(_ text: String) throws -> OrdinaryCompactionVerifiedTerminal {
            let body = try JSONValue.object(["choices": [["message": ["role":"assistant","content":.string(text)],
                                                            "finish_reason":"stop"]]]).encoded()
            return try #require(OrdinaryCompactionTerminalVerifier.verifyCompletion(body: body, status: 200,
                finishReason: "stop", text: text, nativeCalls: [], nativeProgress: false))
        }

        func summarize(_ command: Summary.Command, _ permit: OrdinaryCompactionPostPermit) throws -> Summary.Reply {
            try permit.claim(actualBody: command.expectedBody)
            summaryPosts.append(command.expectedBody)
            try permit.confirmVerifiedResponse(Self.verifiedFixtureTerminal("Past result confirmed."))
            return .init(source: command.source, commandID: command.commandID,
                         postedBody: command.expectedBody, completion: .stopped("Past result confirmed."))
        }

        func retry(_ command: Recovery.RetryCommand, _ permit: OrdinaryCompactionPostPermit) throws -> Recovery.RetryReply {
            try permit.claim(actualBody: command.expectedBody)
            retryPosts.append(command.expectedBody)
            try permit.confirmVerifiedResponse(Self.verifiedFixtureTerminal("Synthetic successor"))
            return .init(successor: command.successor, postedBody: command.expectedBody, status: .accepted)
        }
    }

    private func handle(_ fixture: Fixture, admission: Gate.Admission?,
                        invocation: Hook.Invocation, transport: CaptureTransport) async -> Hook.Outcome {
        let input = Hook.Input(admission: admission, source: fixture.scope, body: fixture.body,
            layout: fixture.layout, limits: .init(maximumSourceBytes: 16_384, maximumSummaryMessageBytes: 1024),
            invocation: invocation, compactionsUsed: 0)
        return await Hook.handle(input, attemptBudget: Recovery.AttemptBudget(source: fixture.scope),
            summaryLimits: .init(maximumEncodedRequestBytes: 32_768, maxOutputTokens: 128),
            currentScope: { transport.current }, advance: { old, next in transport.advance(old, next) },
            summarize: { command, permit in try transport.summarize(command, permit) },
            retry: { command, permit in try transport.retry(command, permit) })
    }

    @Test("Nil, loader-only, nonordinary, server-managed and role-routing admissions leave legacy safety intact")
    func noUnintegratedBypass() async throws {
        #expect(Gate.disposition(nil) == .legacyHandling)
        for value in [admission(path: .legacy), admission(path: .fullHistoryOnly),
                      admission(captured: capture(mode: .pointContext)), admission(captured: capture(mode: .orchestrator)),
                      admission(captured: capture(route: .other)), admission(captured: capture(perRole: true))] {
            #expect(Gate.disposition(value) == .legacyHandling)
        }
        let fixture = try self.fixture()
        let transport = CaptureTransport(fixture)
        let result = await handle(fixture, admission: admission(path: .fullHistoryOnly),
                                  invocation: failed(fixture, observation: observation(fixture)), transport: transport)
        #expect(result == .legacyHandling && result.allowsLegacyHistoryTrim)
        #expect(transport.summaryPosts.isEmpty && transport.retryPosts.isEmpty)
    }

    @Test("The installed path admits only byte-exact route, model, provider, session, visit and route epoch")
    func selectionChangesInvalidateInstalledRoute() {
        let exact = capture()
        #expect(Gate.disposition(admission(captured: exact)) == .boundedOrdinaryRecovery)
        for current in [
            capture(mode: .orchestrator), capture(route: .other), capture(perRole: true),
            capture(provider: Data("other".utf8)), capture(model: Data("another-model".utf8)),
            capture(endpoint: Data("http://127.0.0.1:50001/v1".utf8)), capture(session: Data("chat-B".utf8)),
            capture(visit: UUID()), capture(epoch: UUID())
        ] {
            #expect(Gate.disposition(admission(captured: exact, current: current)) == .staleOrdinaryAdmission)
        }
        #expect(Gate.disposition(admission(captured: exact, path: .fullHistoryWithBoundedRecovery(capture(epoch: UUID()))))
                == .staleOrdinaryAdmission)
        let nfc = capture(provider: Data("é".utf8))
        let nfd = capture(provider: Data("e\u{301}".utf8))
        #expect(Gate.disposition(admission(captured: nfc, current: nfd)) == .staleOrdinaryAdmission)
    }

    @Test("Installed ordinary route never falls through generic oversized, 503, 413, EOF or output-cap trim")
    func noGenericOrdinaryHistoryTrim() async throws {
        let fixture = try self.fixture()
        let generic = [
            observation(fixture, status: 503),
            observation(fixture, status: 413),
            observation(fixture, body: #"{"error":{"code":"max_tokens","message":"context window"}}"#),
            observation(fixture, body: #"{"error":{"message":"context_length_exceeded"}}"#),
            Classifier.Observation.endOfStream, .providerFinish, .transportFailure
        ]
        let transport = CaptureTransport(fixture)
        for failure in generic {
            let outcome = await handle(fixture, admission: admission(),
                                       invocation: failed(fixture, observation: failure), transport: transport)
            #expect(outcome == .preserveOrdinaryHistory && !outcome.allowsLegacyHistoryTrim)
        }
        #expect(transport.summaryPosts.isEmpty && transport.retryPosts.isEmpty)
        let preflight = await handle(fixture, admission: admission(), invocation: .beforePost, transport: transport)
        #expect(preflight == .recovery(.unchanged(.unknown)) && !preflight.allowsLegacyHistoryTrim)
        #expect(transport.summaryPosts.isEmpty && transport.retryPosts.isEmpty)
    }

    @Test("Current route change or wrong physical request is held, not legacy trim or another provider")
    func staleActiveRouteHasNoPost() async throws {
        let fixture = try self.fixture()
        let transport = CaptureTransport(fixture)
        let staleRoute = admission(current: capture(endpoint: Data("http://127.0.0.1:50001/v1".utf8), epoch: UUID()))
        let failedInvocation = failed(fixture, observation: observation(fixture))
        let stale = await handle(fixture, admission: staleRoute, invocation: failedInvocation, transport: transport)
        #expect(stale == .held(.staleRouteOrSnapshot) && !stale.allowsLegacyHistoryTrim)
        let wrongBody = await handle(fixture, admission: admission(),
            invocation: failed(fixture, observation: observation(fixture), postedBody: Data("foreign".utf8)), transport: transport)
        #expect(wrongBody == .held(.stalePhysicalRequest) && !wrongBody.allowsLegacyHistoryTrim)
        let old = fixture.scope.owner
        let foreign = Classifier.Owner(chatID: old.chatID, turnID: old.turnID, requestID: old.requestID,
            attemptID: UUID(), routeEpochID: old.routeEpochID, providerID: old.providerID, modelID: old.modelID)
        let wrongAttempt = await handle(fixture, admission: admission(),
            invocation: failed(fixture, observation: observation(fixture), owner: foreign), transport: transport)
        #expect(wrongAttempt == .held(.stalePhysicalRequest) && !wrongAttempt.allowsLegacyHistoryTrim)
        #expect(transport.summaryPosts.isEmpty && transport.retryPosts.isEmpty)
    }

    @Test("Exact positive current provider rejection enters only the bounded recovery service and one successor")
    func exactTypedOverflowUsesRecovery() async throws {
        let fixture = try self.fixture()
        let transport = CaptureTransport(fixture)
        let result = await handle(fixture, admission: admission(),
                                  invocation: failed(fixture, observation: observation(fixture)), transport: transport)
        guard case .recovery(.successorAccepted(let receipt)) = result else {
            Issue.record("Expected accepted bounded successor")
            return
        }
        #expect(!result.allowsLegacyHistoryTrim)
        #expect(transport.summaryPosts.count == 1 && transport.retryPosts.count == 1)
        #expect(receipt.successor.owner.providerID == fixture.scope.owner.providerID)
        let after = try #require(transport.retryPosts.first)
        #expect(after.count < fixture.body.count)
        let oldMessages = try #require(JSONValue.parsedIfJSON(fixture.body)?["messages"]?.arrayValue)
        let newMessages = try #require(JSONValue.parsedIfJSON(after)?["messages"]?.arrayValue)
        #expect(try JSONValue.array(Array(newMessages.suffix(3))).encoded()
                == JSONValue.array(Array(oldMessages.suffix(3))).encoded())
        #expect(receipt.compactedGroupIDs == [Data("old".utf8)])
        #expect(receipt.preservedGroupIDs == [Data("latest".utf8)])
    }
}
