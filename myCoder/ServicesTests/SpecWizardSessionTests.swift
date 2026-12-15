import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

final class SessionFakeProvider: SpecCompletionProviding {
    var responses: [Result<String, Error>]
    private(set) var requests: [SpecCompletionRequest] = []
    /// Runs before each response is returned so a test can pause a request in
    /// flight and inspect the published state while the planner is working.
    var beforeResponse: (() async -> Void)?

    init(responses: [Result<String, Error>]) {
        self.responses = responses
    }

    func complete(_ request: SpecCompletionRequest) async throws -> String {
        requests.append(request)
        if let beforeResponse {
            await beforeResponse()
        }
        guard !responses.isEmpty else { throw SpecPlannerServiceError.emptyResponse }
        return try responses.removeFirst().get()
    }
}

/// Holds a planner request open until the test opens it.
final class PlannerGate {
    var continuation: CheckedContinuation<Void, Never>?
    private(set) var isBlocked = false
    var isOpen = false

    func wait() async {
        if isOpen { return }
        isBlocked = true
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

/// Records the model/provider pairs the session asks the host to route.
final class ProviderCallRecorder {
    private(set) var calls: [(model: String, providerID: String?)] = []

    func record(model: String, providerID: String?) {
        calls.append((model, providerID))
    }
}

@MainActor
@Suite("Spec wizard session")
struct SpecWizardSessionTests {

    @MainActor
    func withSession(
        responses: [Result<String, Error>],
        projectFiles: [String: String] = [:],
        languageProvider: @escaping () -> AppLanguage = { .english },
        routeProvider: @escaping (String, String?) -> SpecPlannerRoute? = { model, _ in
            .openAICompatible(baseURL: "http://127.0.0.1:9999/v1", apiKey: nil, model: model)
        },
        body: (SpecWizardSession, ProjectSpecStore, SessionFakeProvider) async throws -> Void
    ) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-spec-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (path, content) in projectFiles {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        defer {
            ProjectDatabaseManager.evictProject(projectPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let manager = try TestDatabaseScratch.manager(forProjectPath: dir.path)
        let provider = SessionFakeProvider(responses: responses)
        let session = SpecWizardSession(
            projectPath: dir.path,
            projectName: "Notes",
            database: manager,
            providerID: "test-provider",
            planner: SpecPlannerService(provider: provider),
            routeProvider: routeProvider,
            languageProvider: languageProvider
        )
        try await body(session, manager.makeSpecStore(), provider)
    }

    @MainActor
    func prepare(_ session: SpecWizardSession) {
        session.draft.goal = "Offline notes app"
        session.draft.stack = "SwiftUI"
        session.draft.constraints = "No network"
        session.draft.plannerModel = "free"
        session.draft.coderModel = "free"
        #expect(session.saveDraft())
    }

    @Test("The planner route uses the provider stored in the draft")
    @MainActor
    func usesDraftProviderForRouting() async throws {
        let question = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"done":false}"#
        let recorder = ProviderCallRecorder()
        try await withSession(
            responses: [.success(question)],
            routeProvider: { model, providerID in
                recorder.record(model: model, providerID: providerID)
                return .openAICompatible(baseURL: "http://127.0.0.1:9999/v1", apiKey: nil, model: model)
            }
        ) { session, _, _ in
            session.draft.plannerModel = "free"
            session.draft.coderModel = "free"
            session.draft.plannerProviderID = "custom-provider"
            _ = await session.submitAnswer("")
            #expect(recorder.calls.count == 1)
            #expect(recorder.calls.first?.model == "free")
            #expect(recorder.calls.first?.providerID == "custom-provider")
            #expect(session.currentQuestion?.question == "Target OS?")
        }
    }

    @Test("Interview turns persist and completion is derived from the planner")
    @MainActor
    func interviewPersists() async throws {
        let question = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"done":false}"#
        let final = #"{"id":"final","done":true,"summary":"A macOS notes app"}"#
        try await withSession(responses: [.success(question), .success(final)]) { session, store, _ in
            prepare(session)
            await session.submitAnswer("")
            #expect(session.currentQuestion?.question == "Target OS?")
            #expect(session.draft.step == .interview)
            #expect(session.turns.count == 1)

            await session.submitAnswer("macOS")
            #expect(session.draft.interviewComplete)
            #expect(session.completedSummary == "A macOS notes app")
            #expect(session.currentQuestion == nil)
            #expect(session.draft.step == .specification)
            let storedTurns = try store.turns(projectID: ProjectIdentityLogic.projectID(for: session.projectPath))
            #expect(storedTurns.count == 3)

            let second = SpecWizardSession(
                projectPath: session.projectPath,
                projectName: "Notes",
                database: try TestDatabaseScratch.manager(forProjectPath: session.projectPath),
                providerID: "test-provider",
                planner: SpecPlannerService(provider: SessionFakeProvider(responses: [])),
                routeProvider: { model, _ in .openAICompatible(baseURL: "http://127.0.0.1:9999/v1", apiKey: nil, model: model) }
            )
            #expect(second.draft.interviewComplete)
            #expect(second.turns.count == 3)
            #expect(second.completedSummary == "A macOS notes app")
        }
    }

    @Test("The answered question card hides while the planner works and returns with the next question")
    @MainActor
    func answeredQuestionCardHidesUntilNextQuestion() async throws {
        let first = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"done":false}"#
        let second = #"{"id":"q2","question":"Which storage?","suggested_answers":["SQLite"],"done":false}"#
        try await withSession(responses: [.success(first), .success(second)]) { session, _, provider in
            prepare(session)
            await session.submitAnswer("")
            #expect(session.currentQuestion?.question == "Target OS?")
            #expect(session.isQuestionCardVisible)

            let gate = PlannerGate()
            provider.beforeResponse = { await gate.wait() }
            let answer = Task { await session.submitAnswer("macOS") }
            // Bounded wait: if the planner is never reached, fail fast instead
            // of spinning forever on the MainActor (98% CPU, hangs the suite).
            var waited = 0
            while !gate.isBlocked && waited < 500 {
                await Task.yield()
                waited += 1
            }
            #expect(gate.isBlocked, "planner must be reached; otherwise the gate loop would hang")
            #expect(!session.isQuestionCardVisible)
            gate.open()
            _ = await answer.value
            #expect(session.currentQuestion?.question == "Which storage?")
            #expect(session.isQuestionCardVisible)
        }
    }

    @Test("A failed answer puts the question card back and stores no duplicate answer")
    @MainActor
    func failedAnswerKeepsQuestionCardVisible() async throws {
        let first = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"done":false}"#
        let second = #"{"id":"q2","question":"Which storage?","suggested_answers":["SQLite"],"done":false}"#
        try await withSession(responses: [.success(first), .failure(SpecPlannerServiceError.emptyResponse), .success(second)]) { session, _, _ in
            prepare(session)
            await session.submitAnswer("")
            #expect(session.isQuestionCardVisible)

            await session.submitAnswer("macOS")
            #expect(session.errorMessage != nil)
            #expect(session.currentQuestion?.question == "Target OS?")
            #expect(session.isQuestionCardVisible)
            // The failed turn stored nothing: retrying must not leave two
            // identical answers in the transcript.
            #expect(session.turns.count == 1)

            session.errorMessage = nil
            await session.submitAnswer("macOS")
            #expect(session.turns.map(\.content).filter { $0 == "macOS" }.count == 1)
            #expect(session.currentQuestion?.question == "Which storage?")
            #expect(session.turns.count == 3)
        }
    }

    @Test("A clarification that fails keeps the summary on screen")
    @MainActor
    func failedClarificationKeepsSummary() async throws {
        try await withSession(responses: [.failure(SpecPlannerServiceError.emptyResponse)]) { session, _, _ in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())

            let ok = await session.clarify("It must run on Windows too")

            #expect(ok == false)
            #expect(session.errorMessage != nil)
            #expect(session.draft.interviewComplete)
            #expect(session.draft.visibleStep == .interview)
            // No orphan correction turn is left behind for a retry to duplicate.
            #expect(session.turns.isEmpty)
        }
    }

    @Test("A planner that stays uncertain is asked again, within a bounded budget")
    @MainActor
    func uncertainPlannerIsBounded() async throws {
        let first = #"{"id":"q1","question":"Target OS?","done":false}"#
        let premature1 = #"{"id":"final","done":true,"uncertainty":0.6,"summary":"An app"}"#
        let premature2 = #"{"id":"final","done":true,"uncertainty":0.5,"summary":"An app"}"#
        let premature3 = #"{"id":"final","done":true,"uncertainty":0.4,"summary":"An app"}"#
        let question = #"{"id":"q2","question":"Which storage?","done":false}"#
        try await withSession(responses: [.success(first), .success(premature1), .success(premature2), .success(question)]) { session, _, provider in
            prepare(session)
            await session.submitAnswer("")

            await session.submitAnswer("macOS")

            // One initial ask + two bounded re-asks.
            #expect(provider.requests.count == 4)
            #expect(!session.draft.interviewComplete)
            #expect(session.currentQuestion?.question == "Which storage?")
        }

        let stubborn = [
            Result<String, Error>.success(first),
            .success(premature1),
            .success(premature2),
            .success(premature3)
        ]
        try await withSession(responses: stubborn) { session, _, provider in
            prepare(session)
            await session.submitAnswer("")

            await session.submitAnswer("macOS")

            // The budget is exhausted rather than spinning forever: one
            // initial ask + exactly two re-asks.
            #expect(provider.requests.count == 4)
            #expect(session.draft.interviewComplete)
        }
    }

    @Test("A finished interview above the uncertainty threshold asks one more question")
    @MainActor
    func doneAboveThresholdKeepsInterviewing() async throws {
        let first = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"uncertainty":0.6,"done":false}"#
        let premature = #"{"id":"final","done":true,"uncertainty":0.4,"summary":"An app"}"#
        let followUp = #"{"id":"q2","question":"Which storage?","suggested_answers":["SQLite"],"uncertainty":0.3,"done":false}"#
        try await withSession(responses: [.success(first), .success(premature), .success(followUp)]) { session, _, provider in
            prepare(session)
            await session.submitAnswer("")
            await session.submitAnswer("macOS")

            #expect(!session.draft.interviewComplete)
            #expect(session.completedSummary == nil)
            #expect(session.currentQuestion?.question == "Which storage?")
            #expect(session.isQuestionCardVisible)
            #expect(provider.requests.count == 3)
        }
    }

    @Test("A finished interview at or below the threshold completes")
    @MainActor
    func doneBelowThresholdCompletes() async throws {
        let first = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"uncertainty":0.4,"done":false}"#
        let done = #"{"id":"final","done":true,"uncertainty":0.05,"summary":"A macOS notes app"}"#
        try await withSession(responses: [.success(first), .success(done)]) { session, _, provider in
            prepare(session)
            await session.submitAnswer("")
            await session.submitAnswer("macOS")

            #expect(session.draft.interviewComplete)
            #expect(session.completedSummary == "A macOS notes app")
            #expect(!session.isQuestionCardVisible)
            #expect(provider.requests.count == 2)
        }
    }

    @Test("A clarification reopens the interview and can ask again")
    @MainActor
    func clarificationReopensInterview() async throws {
        let first = #"{"id":"q1","question":"Target OS?","suggested_answers":["macOS"],"uncertainty":0.4,"done":false}"#
        let done = #"{"id":"final","done":true,"uncertainty":0.05,"summary":"A macOS notes app"}"#
        let followUp = #"{"id":"q2","question":"Windows too?","suggested_answers":["Yes","No"],"uncertainty":0.3,"done":false}"#
        try await withSession(responses: [.success(first), .success(done), .success(followUp)]) { session, _, _ in
            prepare(session)
            await session.submitAnswer("")
            await session.submitAnswer("macOS")
            #expect(session.draft.interviewComplete)

            await session.clarify("It must run on Windows as well")

            #expect(!session.draft.interviewComplete)
            #expect(session.completedSummary == nil)
            #expect(session.currentQuestion?.question == "Windows too?")
            #expect(session.turns.suffix(2).first?.content == "It must run on Windows as well")
        }
    }

    @Test("A fresh wizard opens on setup and keeps the user there while typing")
    @MainActor
    func freshWizardStaysOnSetupWhileTyping() async throws {
        try await withSession(responses: []) { session, _, _ in
            #expect(session.draft.visibleStep == .setup)
            session.draft.goal = "Offline notes app"
            session.draft.stack = "SwiftUI"
            session.draft.plannerModel = "free"
            session.draft.coderModel = "free"
            #expect(session.draft.step == .interview)
            #expect(session.draft.visibleStep == .setup)
        }
    }

    @Test("Going back to setup survives a restart and keeps the data")
    @MainActor
    func goingBackToSetupSurvivesRestart() async throws {
        try await withSession(responses: []) { session, _, _ in
            prepare(session)
            session.draft.interviewComplete = true
            session.draft.specVersion = 1
            #expect(session.saveDraft())
            #expect(session.go(to: .specification))
            #expect(session.draft.visibleStep == .specification)

            #expect(session.go(to: .setup))
            #expect(session.draft.visibleStep == .setup)
            #expect(session.draft.step == .decomposition)

            let second = SpecWizardSession(
                projectPath: session.projectPath,
                projectName: "Notes",
                database: try TestDatabaseScratch.manager(forProjectPath: session.projectPath),
                providerID: "test-provider",
                planner: SpecPlannerService(provider: SessionFakeProvider(responses: [])),
                routeProvider: { model, _ in .openAICompatible(baseURL: "http://127.0.0.1:9999/v1", apiKey: nil, model: model) }
            )
            #expect(second.draft.visibleStep == .setup)
            #expect(second.draft.goal == "Offline notes app")
            #expect(second.draft.plannerModel == "free")
        }
    }
}
