import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Real expected-task worker/verification HTTP serialization, with a
/// private DB and one synthetic in-memory transport. No UI, network,
/// provider settings domain, or real tool execution.
@MainActor
@Suite("Actual strategy worker physical request and retirement", .serialized)
struct StrategyWorkerPhysicalWireTests {
    @Test("Actual worker and verifier physical JSON use generated strategy assignments, not the authored objection")
    func strategyWorkerPhysicalAssignmentsOmitObjection() async throws {
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
        let log = try #require(AppLog.scopedTestLogDestination)
        let scratch = log.deletingLastPathComponent().deletingLastPathComponent()
        let project = scratch.appendingPathComponent("strategy-physical-wire-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: project) }
            catch { Issue.record("Private strategy fixture cleanup failed: \(error)") }
        }
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let parent = UUID().uuidString, foreign = UUID().uuidString
        try db.insertProject(id: project.path, name: "Wire fixture", path: project.path)
        for id in [parent, foreign] {
            try db.insertSession(id: id, projectId: project.path, title: "Synthetic wire", directory: project.path)
        }
        let prior = "Создай standalone файл fixtures/e\u{0301}.html. Не трогай README.md."
        let objection = "Почему ты начал с нуля вместо готового проекта? ONLY_RAW_OBJECTION_733"
        let foreignText = "ONLY_FOREIGN_OWNER_733"
        let currentID = UUID().uuidString
        try db.insertMessage(id: UUID().uuidString, sessionId: parent, role: "user", content: prior)
        try db.insertMessage(id: UUID().uuidString, sessionId: parent, role: "assistant", content: "ONLY_PRIOR_ASSISTANT_733")
        try db.insertMessage(id: UUID().uuidString, sessionId: foreign, role: "user", content: foreignText)
        try #require(bridge.saveMessageReportingFailure(.init(id: currentID, role: .user, content: objection,
            parts: MessagePartsBuilder.displayParts(text: objection, images: [])), sessionId: parent))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: parent, expectedDirectory: project.path, expectedGeneration: generation)
        let evidence = try await bridge.preparePreviousTaskGuidanceHuman(scope: scope, currentUserID: currentID,
                                                                          currentPrompt: objection)
        try #require(evidence.map { Data($0.utf8) } == Data(prior.utf8))
        let assignment = OrchestratorWorkOrder.compose(objection, plan: nil, priorRequirements: evidence)
        try #require(assignment.contains("Pause implementation.") && assignment.contains("No edits.")
            && Data(assignment.utf8).range(of: Data(prior.utf8)) != nil)
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: parent, text: objection)
        store.add(task)
        let endpoint = try #require(URL(string: "https://strategy-wire.invalid/v1"))
        let wire = StrategyAssignmentWire()
        var context = SubagentRunner.Context(parentSessionID: parent, projectKey: project.path, directory: project.path,
            projectRoot: project.path, transport: .openAICompatible(baseURL: endpoint, apiKey: "", model: "fixture"))
        // An explicit empty catalog, nil provider ID/key and no quota gate never read
        // the shared catalog or defaults. Disable live diagnostics as well.
        context.requestDatabase = bridge
        context.requestQuotaProviders = []
        context.requestDiagnostics = .init(isEnabled: { false }, log: { _ in })
        context.directTransport = wire
        context.strategySearchFetch = { _ in
            Issue.record("Unexpected strategy search during the exact prompt-only fixture")
            throw URLError(.unsupportedURL)
        }
        let dispatcher = ExpectedTaskDispatcher(store: store)
        await dispatcher.enqueue(taskID: task.id, sessionID: parent, context: context, prompt: assignment)?.value
        let completed = try #require(store.task(id: task.id))
        let child = try #require(completed.childSessionID), verifier = try #require(completed.verifySessionID)
        try #require(completed.status == .done && child != verifier)
        let saved = try db.getSessionsByProject(projectId: project.path).filter { $0.parentSessionId == parent }
        #expect(Set(saved.map(\.id)) == Set([child, verifier]) && saved.allSatisfy { $0.subagentStatus == SubagentRunner.statusDone })
        let childRows = try db.getMessagesBySession(sessionId: child)
        let verifyRows = try db.getMessagesBySession(sessionId: verifier)
        #expect(childRows.map(\.role) == ["user", "assistant"] && childRows.last?.content == StrategyAssignmentWire.report)
        #expect(verifyRows.map(\.role) == ["user", "assistant"] && verifyRows.last?.content == "VERDICT: PASS")
        let bodies = await wire.bodies
        try #require(bodies.count == 2)
        for (index, body) in bodies.enumerated() {
            let object = try #require(try JSONValue.decode(body).objectValue)
            let rows = try #require(object["messages"]?.arrayValue).compactMap(\.objectValue)
            try #require(rows.count == 2 && rows.compactMap { $0["role"]?.stringValue } == ["system", "user"])
            let system = try #require(rows[0]["content"]?.stringValue)
            let user = try #require(rows[1]["content"]?.stringValue)
            #expect(system.contains("Independent strategy research"))
            for marker in ["ONLY_RAW_OBJECTION_733", foreignText, "ONLY_PRIOR_ASSISTANT_733"] {
                #expect(!system.contains(marker) && !user.contains(marker))
            }
            if index == 0 { #expect(user.utf8.elementsEqual(assignment.utf8)) }
            else { #expect(user.utf8.elementsEqual(ExpectedTaskVerificationLogic.verificationPrompt(task: task,
                result: StrategyAssignmentWire.report, assignment: assignment).utf8)) }
        }
        let authored = try db.getMessagesBySession(sessionId: parent).filter { $0.role == "user" }
        #expect(authored.map { Data($0.content.utf8) } == [Data(prior.utf8), Data(objection.utf8)])

        let deniedWire = StrategyAssignmentWire()
        context.directTransport = deniedWire
        context.requestAuthorization = { throw CancellationError() }
        let denied = await ExpectedTaskDispatcher.defaultWorker(description: "Task: Independent strategy research",
            prompt: assignment, context: context)
        #expect(denied.failed && denied.childID.isEmpty && denied.text == CapturedSubagentGuidance.unavailable)
        #expect(await deniedWire.bodies.isEmpty)

        // Admitted before creating the child, retired before any provider POST.
        let retiredWire = StrategyAssignmentWire()
        let fence = StrategyWireFence()
        context.directTransport = retiredWire
        context.requestAuthorization = { try fence.admitFirst() }
        let retired = await ExpectedTaskDispatcher.defaultWorker(description: "Task: Independent strategy research",
            prompt: assignment, context: context)
        #expect(retired.failed && !retired.childID.isEmpty && fence.checks >= 2)
        #expect(await retiredWire.bodies.isEmpty)

        // The encoder's sink is evaluated after request serialization, between
        // the two actual DirectRequestDispatch checks. Retire there, not at a
        // fragile guessed authorization-call number. The sink never logs.
        let physicalWire = StrategyAssignmentWire()
        let physicalFence = StrategyPhysicalPostingFence()
        context.directTransport = physicalWire
        context.requestAuthorization = { try physicalFence.admit() }
        context.requestDiagnostics = .init(isEnabled: { physicalFence.retire(); return false },
            log: { _ in Issue.record("Unexpected strategy diagnostic log") })
        let physical = await ExpectedTaskDispatcher.defaultWorker(description: "Task: Independent strategy research",
            prompt: assignment, context: context)
        #expect(physicalFence.retired && physical.failed && !physical.childID.isEmpty)
        #expect(await physicalWire.bodies.isEmpty)

        // The actual fake HTTP transport already received one encoded body;
        // retire the original owner before returning its synthetic response.
        let replyFence = StrategyPhysicalPostingFence()
        let replyWire = StrategyAssignmentWire(retireAfterBody: replyFence)
        context.directTransport = replyWire
        context.requestAuthorization = { try replyFence.admit() }
        context.requestDiagnostics = .init(isEnabled: { false }, log: { _ in })
        let late = await ExpectedTaskDispatcher.defaultWorker(description: "Task: Independent strategy research",
            prompt: assignment, context: context)
        try #require(replyFence.retired && late.failed && !late.childID.isEmpty)
        #expect(await replyWire.bodies.count == 1)
        let lateRows = try db.getMessagesBySession(sessionId: late.childID)
        #expect(lateRows.map(\.role) == ["user"] && lateRows.first?.content.utf8.elementsEqual(assignment.utf8) == true)
        let lateSession = try #require(try db.getSessionsByProject(projectId: project.path)
            .first { $0.id == late.childID })
        #expect(lateSession.parentSessionId == parent && lateSession.subagentStatus == SubagentRunner.statusFailed)
    }

    @MainActor private final class StrategyWireFence {
        private(set) var checks = 0
        func admitFirst() throws {
            checks += 1
            guard checks == 1 else { throw CancellationError() }
        }
    }

    private final class StrategyPhysicalPostingFence: Sendable {
        private let state = Mutex(false)
        var retired: Bool { state.withLock { $0 } }
        func retire() { state.withLock { $0 = true } }
        func admit() throws { guard !retired else { throw CancellationError() } }
    }

    private actor StrategyAssignmentWire: DirectChatTransport {
        static let report = "Compare license and offline dependencies before selecting an existing implementation."
        private(set) var bodies: [Data] = []
        private let retireAfterBody: StrategyPhysicalPostingFence?
        init(retireAfterBody: StrategyPhysicalPostingFence? = nil) { self.retireAfterBody = retireAfterBody }
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            guard url == "https://strategy-wire.invalid/v1/chat/completions", headers["Authorization"] == nil,
                  bodies.count < 2 else { Issue.record("Unexpected strategy wire route"); return nil }
            bodies.append(body)
            retireAfterBody?.retire()
            let reply = bodies.count == 1 ? Self.report : "VERDICT: PASS"
            do { return (200, try JSONSerialization.data(withJSONObject: ["choices": [
                ["message": ["role": "assistant", "content": reply], "finish_reason": "stop"]]])) }
            catch { Issue.record(error); return nil }
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            Issue.record("Unexpected strategy wire GET"); return nil
        }
    }

}
