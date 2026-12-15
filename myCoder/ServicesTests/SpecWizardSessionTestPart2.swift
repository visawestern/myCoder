import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

extension SpecWizardSessionTests {
    @Test("A step the data has not unlocked cannot be opened")
    @MainActor
    func unreachedStepIsRefused() async throws {
        try await withSession(responses: []) { session, _, _ in
            prepare(session)
            #expect(session.draft.visibleStep == .setup)
            #expect(session.draft.step == .interview)

            #expect(session.go(to: .decomposition) == false)
            #expect(session.errorMessage != nil)
            #expect(session.draft.visibleStep == .setup)
        }
    }

    @Test("The specification step opens the tasks step when the spec is written")
    @MainActor
    func specificationMovesToTasksStep() async throws {
        try await withSession(responses: [.success("# Spec")]) { session, _, _ in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())
            #expect(session.go(to: .specification))

            await session.generateSpecification()

            #expect(session.errorMessage == nil)
            #expect(session.draft.visibleStep == .decomposition)
            #expect(session.go(to: .specification))
            #expect(session.draft.visibleStep == .specification)
        }
    }

    @Test("Clarifying reopens the interview step")
    @MainActor
    func clarifyOpensInterviewStep() async throws {
        let followUp = #"{"id":"q2","question":"Windows too?","done":false}"#
        try await withSession(responses: [.success(followUp)]) { session, _, _ in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())
            #expect(session.go(to: .specification))
            #expect(session.draft.visibleStep == .specification)

            await session.clarify("It must run on Windows as well")

            #expect(session.draft.visibleStep == .interview)
            #expect(session.currentQuestion?.question == "Windows too?")
        }
    }

    @Test("Interview requests use the language from settings")
    @MainActor
    func interviewUsesSettingsLanguage() async throws {
        let question = #"{"id":"q1","question":"Какая платформа?","suggested_answers":["macOS"],"done":false}"#
        try await withSession(
            responses: [.success(question)],
            languageProvider: { .russian }
        ) { session, _, provider in
            prepare(session)
            await session.submitAnswer("")
            let system = provider.requests[0].messages.first?.content ?? ""
            #expect(system.contains("Russian"))
        }
    }

    @Test("Specification and decomposition are stored as immutable rows")
    @MainActor
    func specificationAndDecomposition() async throws {
        let spec = "# Notes\n\nBuild an offline notes app."
        let decomposition = """
        {"nodes":[
          {"key":"N1","title":"Storage","description":"Local store","kind":"task",
           "acceptance_criteria":["Survives restart"],"depends_on":[]},
          {"key":"N2","title":"Editor","description":"Text editor","kind":"task",
           "acceptance_criteria":["Edits text"],"depends_on":["N1"]}
        ]}
        """
        try await withSession(responses: [.success(spec), .success(decomposition)]) { session, store, provider in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())

            await session.generateSpecification()
            #expect(session.errorMessage == nil)
            #expect(session.draft.specVersion == 1)
            #expect(session.latestRevision?.contentMarkdown == spec)
            #expect(provider.requests.count == 1)

            await session.generateDecomposition()
            #expect(session.errorMessage == nil)
            #expect(session.nodes.count == 2)
            #expect(session.draft.decompositionNodeCount == 2)
            #expect(session.draft.step == .ready)
            let revisionID = try #require(session.latestRevision?.id)
            #expect(try store.edges(revisionID: revisionID).count == 1)
            let editor = try #require(session.nodes.first { $0.externalKey == "N2" })
            #expect(session.dependencies(of: editor).map(\.externalKey) == ["N1"])
            #expect(session.finishWizard(forced: false))
            #expect(session.draft.status == .complete)
        }
    }

    @Test("A new specification revision starts a fresh decomposition")
    @MainActor
    func newRevisionResetsDecomposition() async throws {
        let first = "# Version one"
        let second = "# Version two"
        let decomposition = """
        {"nodes":[{"key":"N1","title":"One","description":"Do it","kind":"task",
        "acceptance_criteria":["Works"],"depends_on":[]}]}
        """
        try await withSession(responses: [.success(first), .success(decomposition), .success(second)]) { session, store, _ in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())

            await session.generateSpecification()
            await session.generateDecomposition()
            let firstRevisionID = try #require(session.latestRevision?.id)
            #expect(session.nodes.count == 1)

            await session.generateSpecification()
            #expect(session.draft.specVersion == 2)
            #expect(session.nodes.isEmpty)
            #expect(session.draft.decompositionNodeCount == 0)
            #expect(session.draft.step == .decomposition)
            #expect(try store.nodes(revisionID: firstRevisionID).count == 1)
        }
    }

    @Test("Saving the draft does not mutate the published draft")
    @MainActor
    func saveDoesNotLoop() async throws {
        try await withSession(responses: []) { session, _, _ in
            prepare(session)
            let before = session.draft.updatedAt
            #expect(session.saveDraft())
            #expect(session.draft.updatedAt == before)
        }
    }

    @Test("Existing project context reaches the specification prompt")
    @MainActor
    func repositoryContextReachesPlanner() async throws {
        try await withSession(
            responses: [.success("# Spec")],
            projectFiles: ["README.md": "# Existing app\n\nPostgres storage."]
        ) { session, _, provider in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())

            await session.generateSpecification()
            #expect(provider.requests.count == 1)
            let prompt = provider.requests[0].messages.map(\.content).joined(separator: "\n")
            #expect(prompt.contains("Postgres storage."))
            #expect(prompt.contains("Repository context"))
        }
    }

    @Test("Node status changes persist and revision history keeps every version")
    @MainActor
    func nodeStatusAndRevisionHistory() async throws {
        let first = "# Version one"
        let second = "# Version two"
        let decomposition = """
        {"nodes":[{"key":"N1","title":"One","description":"Do it","kind":"task",
        "acceptance_criteria":["Works"],"depends_on":[]}]}
        """
        try await withSession(responses: [.success(first), .success(decomposition), .success(second)]) { session, _, _ in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())

            await session.generateSpecification()
            await session.generateDecomposition()
            let node = try #require(session.nodes.first)
            #expect(session.updateNodeStatus(nodeID: node.id, status: "running"))
            #expect(session.nodes.first?.status == "running")
            #expect(!session.updateNodeStatus(nodeID: node.id, status: "not-a-status"))
            #expect(session.nodes.first?.status == "running")

            await session.generateSpecification()
            let versions = session.revisionHistory().map(\.version)
            #expect(versions == [1, 2])
        }
    }

    @Test("Node coding starts one task, links the chat and unlocks dependents when done")
    @MainActor
    func nodeCodingLifecycle() async throws {
        let spec = "# Approved spec"
        let decomposition = """
        {"nodes":[{"key":"N1","title":"One","description":"Do one","kind":"task",
        "acceptance_criteria":["One works"],"depends_on":[]},
        {"key":"N2","title":"Two","description":"Do two","kind":"task",
        "acceptance_criteria":["Two works"],"depends_on":["N1"]}]}
        """
        try await withSession(responses: [.success(spec), .success(decomposition)]) { session, _, _ in
            prepare(session)
            session.draft.interviewComplete = true
            #expect(session.saveDraft())
            await session.generateSpecification()
            await session.generateDecomposition()

            let n1 = try #require(session.nodes.first(where: { $0.externalKey == "N1" }))
            let n2 = try #require(session.nodes.first(where: { $0.externalKey == "N2" }))

            #expect(session.canStartCoding(nodeID: n1.id))
            #expect(!session.canStartCoding(nodeID: n2.id))
            let prompt = try #require(session.startCoding(nodeID: n1.id, sessionID: "chat-1"))
            #expect(prompt.contains("N1"))
            #expect(prompt.contains("One works"))
            #expect(session.nodes.first(where: { $0.id == n1.id })?.status == "running")
            #expect(session.nodeSessions(for: n1.id).first?.state == "active")
            #expect(!session.canStartCoding(nodeID: n2.id))
            #expect(session.startCoding(nodeID: n2.id, sessionID: "chat-2") == nil)

            #expect(session.finishNode(nodeID: n1.id, status: "done"))
            #expect(session.nodeSessions(for: n1.id).first?.state == "done")
            #expect(session.canStartCoding(nodeID: n2.id))
            #expect(session.startCoding(nodeID: n2.id, sessionID: "chat-2") != nil)

            #expect(session.finishNode(nodeID: n2.id, status: "failed"))
            #expect(!session.retryNode(nodeID: n1.id))
            #expect(session.retryNode(nodeID: n2.id))
            #expect(session.nodes.first(where: { $0.id == n2.id })?.status == "pending")
            #expect(session.canStartCoding(nodeID: n2.id))
            #expect(!session.finishNode(nodeID: n2.id, status: "not-a-status"))
        }
    }

    @Test("Forced finish persists without faking a decomposition")
    @MainActor
    func forcedFinish() async throws {
        try await withSession(responses: []) { session, _, _ in
            prepare(session)
            #expect(!session.finishWizard(forced: false))
            #expect(session.errorMessage != nil)
            #expect(session.finishWizard(forced: true))
            #expect(session.draft.status == .forced)

            let raw = try #require(try session.databaseValueForTesting(key: "spec_wizard_draft"))
            let decoded = try JSONDecoder().decode(SpecWizardDraft.self, from: Data(raw.utf8))
            #expect(decoded.status == .forced)
            #expect(decoded.interviewComplete == false)
            #expect(decoded.decompositionNodeCount == 0)
        }
    }
}

extension SpecWizardSession {
    func databaseValueForTesting(key: String) throws -> String? {
        try TestDatabaseScratch.manager(forProjectPath: projectPath).metadataValue(forKey: key)
    }
}
