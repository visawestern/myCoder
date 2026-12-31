import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

private actor ReviewOwnedRouteWire: DirectChatTransport {
    private var posts: [(url: String, headers: [String: String], body: Data)] = []

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        posts.append((url, headers, body))
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"Synthetic verdict"},"finish_reason":"stop"}]}"#.utf8))
    }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    func snapshot() -> [(url: String, headers: [String: String], body: Data)] { posts }
}

@MainActor
@Suite("Owned internal reviewer routes at physical POST", .serialized)
struct OwnedInternalReviewRoutesTests {
    private enum Scenario: CaseIterable, Equatable, Sendable {
        case ownerKey, noOwnerKey, changedBeforePOST
    }

    @Test("Actual internal runner and direct serializer preserve owner domain, reject changed account before physical POST",
          arguments: Scenario.allCases)
    private func physicalRoute(scenario: Scenario) async throws {
        let own = TestDefaults("internal-review-route-owner")
        let foreign = TestDefaults("internal-review-route-foreign")
        defer { own.removeDomain(); foreign.removeDomain() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "mycoder-private-review-routes-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Cannot clean private review route fixture") }
        }
        let id = "owned-review-" + UUID().uuidString
        let model = "fixture-review-model"
        let provider = CustomProvider(id: id, name: "Synthetic review", type: .openAI,
            baseURL: "http://127.0.0.1:1/v1", apiKey: "", models: [model], requiresAPIKey: false)
        let keyName = "api_key_\(id)"
        let ownerKey = "synthetic-owner-" + UUID().uuidString
        foreign.set("synthetic-foreign-" + UUID().uuidString, forKey: keyName)
        if scenario != .noOwnerKey { own.set(ownerKey, forKey: keyName) }
        let ref = InternalModelRef(providerID: id, modelID: model)
        let store = InternalModelStore(defaults: own)
        store.add(ref)
        let captured = try #require(OwnedInternalReviewRoutes(refs: store.models,
            custom: [provider], local: [], defaults: own, home: root))
        try #require(captured.matches(refs: store.models, custom: [provider], local: [], defaults: own, home: root))
        let immutableRoute = await Task.detached { captured.route(for: ref) }.value
        #expect(immutableRoute == captured.route(for: ref))
        #expect(!captured.matches(refs: store.models, custom: [provider], local: [], defaults: foreign, home: root))
        var edited = provider
        edited.baseURL = "http://127.0.0.1:2/v1"
        #expect(!captured.matches(refs: store.models, custom: [edited], local: [], defaults: own, home: root))

        let wire = ReviewOwnedRouteWire()
        let gate = DispatchGate(changeBeforePOST: scenario == .changedBeforePOST, defaults: own, keyName: keyName)
        let authorization: DirectRequestDispatch.Authorization = {
            gate.observe()
            guard captured.matches(refs: [ref], custom: [provider], local: [], defaults: own, home: root)
            else { throw CancellationError() }
        }
        let messages = [DirectChatMessage(role: "system", content: "Review only; no tools."),
                        DirectChatMessage(role: "user", content: "Synthetic owner evidence")]
        do {
            let output = try await InternalModelRunner.complete(messages: messages, store: store, rounds: 1,
                completer: { request in
                    try await captured.complete(request, authorizeDispatch: authorization, transport: wire)
                }, routeResolver: { captured.route(for: $0) }, admitDispatch: { @MainActor in
                    captured.matches(refs: [ref], custom: [provider], local: [], defaults: own, home: root)
                })
            #expect(scenario != .changedBeforePOST)
            #expect(output == "Synthetic verdict")
        } catch is CancellationError {
            #expect(scenario == .changedBeforePOST)
        }
        let posts = await wire.snapshot()
        if scenario == .changedBeforePOST {
            #expect(gate.observations == 2)
            #expect(posts.isEmpty)
            #expect(!captured.matches(refs: [ref], custom: [provider], local: [], defaults: own, home: root))
            return
        }
        try #require(posts.count == 1)
        let post = posts[0]
        #expect(post.url == "http://127.0.0.1:1/v1/chat/completions")
        #expect(post.headers["Authorization"] == (scenario == .ownerKey ? "Bearer " + ownerKey : nil))
        let payload = try #require(try JSONSerialization.jsonObject(with: post.body) as? [String: Any])
        #expect(payload["model"] as? String == model)
        #expect(payload["tools"] == nil)
        let bodyMessages = try #require(payload["messages"] as? [[String: Any]])
        #expect(bodyMessages.compactMap { $0["role"] as? String } == ["system", "user"])
        #expect(bodyMessages.compactMap { $0["content"] as? String } == messages.map { $0.content })
    }

    @MainActor private final class DispatchGate {
        private let changeBeforePOST: Bool
        private let defaults: UserDefaults
        private let keyName: String
        private(set) var observations = 0

        init(changeBeforePOST: Bool, defaults: UserDefaults, keyName: String) {
            self.changeBeforePOST = changeBeforePOST
            self.defaults = defaults
            self.keyName = keyName
        }

        func observe() {
            observations += 1
            if changeBeforePOST && observations == 2 {
                defaults.set("synthetic-changed-" + UUID().uuidString, forKey: keyName)
            }
        }
    }
}
