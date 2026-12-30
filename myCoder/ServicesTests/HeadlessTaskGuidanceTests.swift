import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("G-A6 actual unattended text-only task guidance")
struct HeadlessTaskGuidanceTests {
    private struct Stub: ChatTransport {
        let check: @MainActor (TurnRequest) throws -> Void

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            try await check(request)
            return AsyncThrowingStream { continuation in
                continuation.yield(.requestStarted)
                continuation.yield(.text("Synthetic answer"))
                continuation.yield(.finish(reason: "stop"))
                continuation.finish()
            }
        }
    }

    private let target = RotationTarget(providerID: "fixture", baseURL: "https://fixture.invalid/v1", apiKey: nil, model: "model")

    private func fixture() throws -> (DatabaseBridge, HeadlessDirectTurns, TurnPhaseCenter, TaskGuidanceOwnerReceipt.RouteIdentity) {
        let db = DatabaseBridge(db: .createInMemory())
        for id in ["A", "B"] {
            db.createSession(id: id, projectId: ChatSession.standaloneProjectKey, title: id, directory: "")
        }
        let route = try #require(TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(baseURL: target.baseURL,
            apiKey: nil, model: target.model), providerID: target.providerID, modelID: target.model))
        return (db, HeadlessDirectTurns(), TurnPhaseCenter(), route)
    }

    private func drain(_ jobs: HeadlessDirectTurns, id: String) async throws {
        for _ in 0..<200 {
            if !jobs.isRunning(id) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Unattended task did not settle")
    }

    @Test("Actual headless transport retains canonical language/profile and rules, no schema or synthetic human")
    func actualTextOnlyRequest() async throws {
        let (db, jobs, phases, route) = try fixture()
        let prompt = "Давай обсудим варианты дизайна"
        var requests = 0
        let started = jobs.startGuidanceAware(sessionID: "A", model: target.model, message: prompt,
            systemPrompt: "Use read_file. Preserve confidential material.", bridge: db, phases: phases, guidanceRoute: route) { turn, captured in
                Stub { request in
                    requests += 1
                    let captured = try #require(captured)
                    try captured.authorizeTarget(target, bridge: db, turn: turn, phases: phases)
                    let foreign = RotationTarget(providerID: target.providerID, baseURL: "https://other.invalid/v1", apiKey: nil, model: target.model)
                    #expect(throws: DirectRouteInvalidated.self) {
                        try captured.authorizeTarget(foreign, bridge: db, turn: turn, phases: phases)
                    }
                    #expect(captured.advice.policyVersion == TaskGuidanceCardPlan.policyVersion)
                    #expect(captured.advice.recommendation.recommendedProfile == .brainstorm)
                    #expect(request.tools == nil)
                    #expect(request.messages.last?.content == prompt)
                    let system = try #require(request.messages.first?.content)
                    #expect(system == captured.systemPrompt)
                    #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
                    #expect(system.contains("Explore distinct ideas"))
                    #expect(system.contains("[inactive this turn: read_file is unavailable]"))
                    #expect(system.contains("Preserve confidential material"))
                    #expect(!system.contains("SW.IMPLEMENT") && !system.contains("RED→GREEN"))
                    #expect(db.loadMessages(sessionId: "B").isEmpty)
                }
            }
        let receipt = try #require(started)
        try await drain(jobs, id: "A")
        #expect(requests == 1 && receipt.error == nil)
        #expect(db.loadMessages(sessionId: "A").map(\.content) == [prompt, "Synthetic answer"])
        #expect(db.loadMessages(sessionId: "A").last?.id == receipt.assistantID)
        #expect(phases.phase(for: "A") == .finished)
    }

    @Test("Changed newest physical human after preparation denies actual stream and terminal write")
    func staleOwnerNoDispatch() async throws {
        let (db, jobs, phases, route) = try fixture()
        let started = jobs.startGuidanceAware(sessionID: "A", model: target.model, message: "Brainstorm options",
            systemPrompt: nil, bridge: db, phases: phases, guidanceRoute: route) { _, captured in
                #expect(captured != nil)
                do { try db.db.insertMessage(id: "later-user", sessionId: "A", role: "user", content: "Other task") }
                catch { Issue.record("Could not create stale fixture: \(error)") }
                return Stub { _ in Issue.record("Stale authored owner reached transport") }
            }
        let receipt = try #require(started)
        try await drain(jobs, id: "A")
        #expect(receipt.error == "Headless chat changed")
        #expect(db.loadMessages(sessionId: "A").map(\.content) == ["Brainstorm options", "Other task"])
        #expect(db.loadMessages(sessionId: "B").isEmpty)
    }

    @Test("Physical text-part replacement with identical bytes is not the admitted headless row")
    func changedPhysicalPart() async throws {
        let (db, jobs, phases, route) = try fixture()
        let started = jobs.startGuidanceAware(sessionID: "A", model: target.model, message: "Brainstorm a design",
            systemPrompt: nil, bridge: db, phases: phases, guidanceRoute: route) { _, captured in
                #expect(captured != nil)
                do {
                    let connection = try #require(db.db.db)
                    let row = try #require(db.loadMessages(sessionId: "A").last)
                    try connection.run("UPDATE message_parts SET id='replaced-test-part' WHERE message_id=? COLLATE BINARY", row.id)
                } catch { Issue.record("Could not replace part: \(error)") }
                return Stub { _ in Issue.record("Replaced authored display part reached transport") }
            }
        let received = try #require(started)
        try await drain(jobs, id: "A")
        #expect(received.error == "Headless chat changed")
        #expect(db.loadMessages(sessionId: "A").map(\.content) == ["Brainstorm a design"])
    }

    @Test("Stop still writes its own terminal response after local-only owner revalidation")
    func guidedStopSettles() async throws {
        let (db, jobs, phases, route) = try fixture()
        let started = jobs.startGuidanceAware(sessionID: "A", model: target.model, message: "Brainstorm choices",
            systemPrompt: nil, bridge: db, phases: phases, guidanceRoute: route) { _, captured in
                #expect(captured != nil)
                #expect(jobs.stop("A"))
                return Stub { _ in Issue.record("Stopped guided task reached transport") }
            }
        let received = try #require(started)
        try await drain(jobs, id: "A")
        #expect(received.error == "Turn cancelled")
        #expect(phases.phase(for: "A") == .cancelled)
        #expect(db.loadMessages(sessionId: "A").map(\.content) == ["Brainstorm choices", "Turn cancelled"])
    }

    @Test("Unattended selector is deliberately text only, independent of a mounted Build setting")
    func textOnlyNotExecution() {
        let plan = TaskGuidanceCardPlan.textOnlyAdvice(latestHumanPrompt: "Implement this feature")
        #expect(!plan.recommendation.recommendedProfile.isExecutionOriented)
        #expect(plan.blocks.first == TaskGuidanceCardPlan.invariantBlock)
        #expect(plan.blocks.allSatisfy { !$0.versionedID.hasPrefix("SW.") })
    }
}
