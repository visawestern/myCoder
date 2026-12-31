#if DEBUG
import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// All requests in this injected session receive only synthetic local responses.
/// Record even an unexpected route, rather than allowing a real network fallback.
private final class MountedACPOwnerWire: URLProtocol {
    struct Receipt: Sendable { let url: String; let authorization: String?; let body: Data }
    static let receipts = Mutex<[Receipt]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func body() -> Data {
        if let bytes = request.httpBody { return bytes }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        let capacity = buffer.count
        while true {
            let count = stream.read(&buffer, maxLength: capacity)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let bytes = body()
        Self.receipts.withLock { $0.append(.init(url: url.absoluteString,
            authorization: request.value(forHTTPHeaderField: "Authorization"), body: bytes)) }
        let json = #"{"id":"fixture","object":"chat.completion","created":1,"model":"model-A","choices":[{"index":0,"message":{"role":"assistant","content":"Confirmed original A"},"finish_reason":"stop"}]}"#
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension NativeMountedRoutedTaskGuidanceTests {
    private enum ACPScenario: CaseIterable, Equatable, Sendable {
        case selectedElsewhere, sourceDisabled, otherOriginalRoute, stopped
    }

    @Test("Actual mounted ACP preparation and physical host preserve original source, or deny without POST",
          arguments: ACPScenario.allCases)
    private func mountedCapturedACP(scenario: ACPScenario) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: false) {
            panel, state, store, defaults, local, chat, foreign in
            try await exerciseCapturedACP(panel: panel, state: state, store: store, defaults: defaults,
                local: local, chat: chat, foreign: foreign, scenario: scenario)
        }
    }

    private func exerciseCapturedACP(panel: ChatPanelView, state: AppState, store: MessageStore,
        defaults: TestDefaults, local: LocalProviderConfig, chat: ChatSession, foreign: ChatSession,
        scenario: ACPScenario) async throws {
        let a = CustomProvider(id: "acp-mount-A", name: "Synthetic A", type: .acp,
            baseURL: "https://acp-mount-a.invalid/v1", apiKey: "fixture-key-A", models: ["model-A"], acpEnabled: true)
        let b = CustomProvider(id: "acp-mount-B", name: "Synthetic B", type: .acp,
            baseURL: "https://acp-mount-b.invalid/v1", apiKey: "fixture-key-B", models: ["model-B"], acpEnabled: true)
        state.customProviders = [a, b]
        state.modelRoutingConfiguration = .init(mode: .single)
        if scenario != .otherOriginalRoute {
            state.selectedProviderID = a.id
            state.selectedModel = "model-A"
            state.selectedVariant = "variant-A"
        } else {
            try #require(state.selectedProviderID == local.id)
        }
        ModelCallParametersStore.saveAll(["model-A": .init(temperature: 0.25, maxTokens: 47)], defaults: defaults)
        let prompt = "Synthetic original human A"
        let predecessor = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
        let actual = await panel.prepareDirectSendTurn(text: prompt, files: [], images: [], agentModeOverride: nil,
            retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id, capturedPredecessor: predecessor)
        let prepared = try #require(actual)
        let source = prepared.capturedACPSource
        #expect((source != nil) == (scenario != .otherOriginalRoute))
        let phases = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: chat.id, assistantID: prepared.assistantID, awaitingDispatch: false)
        defer { if phases.isActive(turn) { _ = state.endGeneration(turn, phase: .cancelled) } }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)

        state.selectedSession = foreign
        store.currentSessionID = foreign.id
        state.selectedProviderID = b.id
        state.selectedModel = "model-B"
        state.selectedVariant = "variant-B"
        state.agentMode = .compose
        if scenario == .sourceDisabled {
            var disabled = a
            disabled.isEnabled = false
            state.customProviders = [disabled, b]
        }
        if scenario == .stopped { _ = state.endGeneration(turn, phase: .cancelled) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MountedACPOwnerWire.self]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config)
        MountedACPOwnerWire.receipts.withLock { $0 = [] }
        defer { session.invalidateAndCancel() }

        if scenario == .sourceDisabled {
            await #expect(throws: DirectRouteInvalidated.self) {
                try await panel.runACPDirectTurn(prepared: prepared, turn: turn, modelText: prompt,
                    files: [], images: [], text: prompt, userTimeline: TurnTimeline(), session: session)
            }
        } else if scenario == .stopped {
            await #expect(throws: CancellationError.self) {
                try await panel.runACPDirectTurn(prepared: prepared, turn: turn, modelText: prompt,
                    files: [], images: [], text: prompt, userTimeline: TurnTimeline(), session: session)
            }
        } else {
            let handled = try await ChatCompletionCandidate.$current.withValue(ChatCompletionCandidate()) {
                try await panel.runACPDirectTurn(prepared: prepared, turn: turn, modelText: prompt,
                    files: [], images: [], text: prompt, userTimeline: TurnTimeline(), session: session)
            }
            #expect(handled == (scenario == .selectedElsewhere))
        }
        let receipts = MountedACPOwnerWire.receipts.withLock { $0 }
        if scenario == .selectedElsewhere {
            try #require(receipts.count == 1)
            let receipt = receipts[0]
            #expect(receipt.url == "https://acp-mount-a.invalid/v1/chat/completions")
            #expect(receipt.authorization == "Bearer fixture-key-A")
            let body = try #require(try JSONSerialization.jsonObject(with: receipt.body) as? [String: Any])
            #expect(body["model"] as? String == "model-A" && body["agent"] as? String == "plan")
            #expect(body["variant"] as? String == "variant-A" && body["max_tokens"] as? Int == 47)
            #expect(body["tools"] == nil)
            let saved = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
            #expect(saved.contains(where: { $0.id == prepared.assistantID && $0.content == "Confirmed original A" }))
        } else { #expect(receipts.isEmpty) }
        #expect(try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id).isEmpty)
        #expect(state.selectedSessionID == foreign.id)
    }
}
#endif
