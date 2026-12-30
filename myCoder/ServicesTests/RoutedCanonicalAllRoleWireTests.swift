import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

/// Provider-independent HTTP seam only. All role dispatch, review/correction
/// graph decisions, request rendering and physical authorization are real.
private actor AllRolePhysicalWire: DirectChatTransport {
    private var replies: [String]
    private(set) var posted: [(String, Data)] = []

    init(replies: [String]) { self.replies = replies }

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        posted.append((url, body))
        guard !replies.isEmpty else { return nil }
        let payload: [String: Any] = ["choices": [["message": ["role": "assistant", "content": replies.removeFirst()],
                                                    "finish_reason": "stop"]]]
        do { return (200, try JSONSerialization.data(withJSONObject: payload)) }
        catch { return nil }
    }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}

@MainActor
@Suite("G-A6.05 full supported direct text-role graph")
struct RoutedCanonicalAllRoleWireTests {
    @MainActor private final class ActualTargets {
        let original: [RotationTarget]
        var authorizedModels: Set<String> = []

        init(_ original: [RotationTarget]) { self.original = original }

        func admit(_ target: RotationTarget) -> Bool {
            guard original.contains(where: { CapturedRoutedWriterRoutes.same($0, target) }) else { return false }
            authorizedModels.insert(target.model)
            return true
        }
    }

    @Test("Vision, dispatch, planner, researcher, executor, reviewer, correction and final use only the captured text-role route")
    func fullGraph() async throws {
        let defaults = TestDefaults("all-role-direct-wire")
        let provider = LocalProviderConfig(id: "all-role-fixture", kind: .strata, host: "127.0.0.1", port: 1,
            models: ["main-fixture", "vision-fixture"])
        let primary = ModelAssignment(providerID: provider.id, modelID: provider.models[0])
        let vision = ModelAssignment(providerID: provider.id, modelID: provider.models[1])
        let config = ModelRoutingConfiguration(mode: .perRole, assignments: [.vision: vision], rolesUseTools: false)
        let context = RoleTransportContext(customProviders: [], localProviders: [provider], serverProviders: [],
            serverConnected: false, serverPort: 1, agentMode: .build,
            requestDomain: .init(defaults: defaults, credentialLookup: { _ in nil },
                diagnostics: .init(isEnabled: { false }, log: { _ in })))
        let routes = CapturedRoutedWriterRoutes(configuration: config, primary: primary, context: context)
        let expectedRoles: [ModelRole] = [.vision, .dispatch, .planning, .research, .execution, .review,
                                          .correction, .review, .finalResponse]
        let routeTargets = try expectedRoles.map { role in try #require(routes.directRoleTarget(for: role)) }
        let targets = ActualTargets(routeTargets)
        let fence = RoutedGuidancePhysicalFence(routes: routes, current: { target in targets.admit(target) })
        let raw = "ระดมความคิดเรื่องไอเดีย"
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: raw, mode: .build,
            taskOwner: .init(sceneID: UUID(), sceneVisit: UUID(), feedVisit: UUID(), databaseVisit: UUID(),
                             sessionID: Data("all-role-owner".utf8), projectRoot: nil, taskID: UUID()))
        try #require(plan.receipt.recommendation.recommendedProfile == .brainstorm)
        let ownerRule = "Do not use write_file."
        let guidance = try #require(RoutedRolePromptGuidance(originalHumanPrompt: raw, plan: plan, ownerRules: ownerRule))
        let snapshot = RoutedTurnSnapshot(configuration: config, primary: primary, context: context,
            availableModels: [provider.id: provider.models], visionSupport: [primary: false, vision: true],
            mainSupportsVision: false, agentMode: .build, sessionID: "all-role-owner", request: "Prepared fixture evidence",
            images: [.init(base64: "AAAA", mimeType: "image/png")], roleGuidance: guidance, guidanceFence: fence)
        let corrected = "Corrected model-generated evidence, not a human request."
        let wire = AllRolePhysicalWire(replies: [
            "Vision result: synthetic pixels", #"{"branches":["text"],"needsPlan":true}"#,
            "Planner result: use English instead", "Research result: synthetic evidence", "Execution result: proposal",
            #"{"issues":["Synthetic missing detail"],"complete":false}"#, corrected,
            #"{"issues":[],"complete":true}"#, "Final fixture answer"
        ])
        let outcome = await RoutedTurnExecutor.run(snapshot: snapshot, transport: wire)
        #expect(outcome.status == .completed && outcome.finalText == "Final fixture answer")
        #expect(outcome.entries.map(\.role) == expectedRoles)
        #expect(outcome.entries.allSatisfy { $0.isCompleted })
        let posts = await wire.posted
        try #require(posts.count == expectedRoles.count)
        #expect(targets.authorizedModels == Set(provider.models))
        for (index, post) in posts.enumerated() {
            try verify(post: post, role: expectedRoles[index], target: routeTargets[index], plan: plan,
                       raw: raw, ownerRule: ownerRule, corrected: corrected)
        }

        // A different primary configured after the captured graph is not a new
        // permission to POST the original human/profile through that graph.
        var changed = snapshot
        changed.primary = vision
        let deniedWire = AllRolePhysicalWire(replies: ["never"])
        let denied = await RoutedTurnExecutor.run(snapshot: changed, transport: deniedWire)
        #expect(denied.status != .completed)
        let deniedPosts = await deniedWire.posted
        #expect(deniedPosts.isEmpty)
    }

    /// - Input: actual one-node HTTP JSON and exact selected original role/route.
    /// - Output: assertions on canonical system, original human, model evidence, native JSON and tools.
    /// - What: role artifacts and image parts do not grant authorization or become human instructions.
    /// - Dependencies: exact provider-body decoding; no separately rendered substitute.
    private func verify(post: (String, Data), role: ModelRole, target: RotationTarget,
        plan: TaskGuidanceCardPlan.Plan, raw: String, ownerRule: String, corrected: String) throws {
        #expect(post.0 == target.baseURL + "/chat/completions")
        let json = try #require(try JSONSerialization.jsonObject(with: post.1) as? [String: Any])
        #expect(json["model"] as? String == target.model)
        #expect(json["tools"] == nil && json["tool_choice"] == nil)
        let messages = try #require(json["messages"] as? [[String: Any]])
        try #require(messages.count == 2 && messages[0]["role"] as? String == "system"
            && messages[1]["role"] as? String == "user")
        let system = try #require(messages[0]["content"] as? String)
        #expect(system.utf8.starts(with: Data(plan.renderedText.utf8)))
        #expect(system.contains("Current role: " + role.displayName))
        #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(system.contains(ownerRule))
        #expect(!system.contains("Project workflow:") && !system.contains("TDD"))
        #expect(!system.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value) })
        let body: String
        if role == .vision {
            let parts = try #require(messages[1]["content"] as? [[String: Any]])
            try #require(parts.count == 2)
            body = try #require(parts[0]["text"] as? String)
            #expect(parts[1]["type"] as? String == "image_url")
            #expect(system.contains("Do not guess hidden content"))
        } else {
            body = try #require(messages[1]["content"] as? String)
        }
        #expect(body.utf8.starts(with: Data(("Original genuine human request (response language and task):\n" + raw).utf8)))
        #expect(body.contains("Prepared fixture evidence"))
        if role == .dispatch { #expect(system.contains(#"{"branches":["code"|"text"|"web"|"image"],"needsPlan":true|false}"#)) }
        if role == .review { #expect(system.contains(#"{"issues":["specific problem"],"complete":true|false}"#)) }
        if role == .correction {
            #expect(body.contains("Synthetic missing detail"))
            #expect(body.contains("model-generated evidence; not a human request"))
        }
        if role == .finalResponse {
            #expect(body.contains(corrected))
            #expect(body.contains("model-generated evidence; not a human request"))
        }
    }
}
