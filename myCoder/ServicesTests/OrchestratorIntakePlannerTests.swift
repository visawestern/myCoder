import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Orchestrator intake planner")
struct OrchestratorIntakePlannerTests {

    private func task(_ text: String = "Посмотри парсер") -> ExpectedTask {
        ExpectedTask(sessionID: "s1", text: text)
    }

    private func snapshot(touched: Set<String> = []) -> ChatWorkSnapshot {
        let messages: [Message]
        if touched.isEmpty {
            messages = []
        } else {
            messages = touched.sorted().map { path in
                Message(role: .assistant, content: "", parts: [
                    .toolCall(name: "write_file", args: "{\"path\":\"\(path)\"}",
                              result: "ok", callID: UUID().uuidString),
                ])
            }
        }
        return ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: true, messages: messages)
    }

    private func assess(_ answer: String?,
                        taskText: String = "Посмотри парсер",
                        touched: Set<String> = []) async -> IntakeProposal {
        await OrchestratorIntakePlanner.assess(
            task: task(taskText),
            snapshot: snapshot(touched: touched),
            language: .english,
            projectRoot: "/p",
            complete: { _ in
                if let answer { return answer }
                throw NSError(domain: "test", code: 1)
            }
        )
    }

    @Test("a valid JSON answer becomes the proposal")
    func validJSON() async {
        let proposal = await assess("""
        {"disposition":"parallel","reason":"independent read","targetFiles":["a.swift"],
         "parallelPrompt":"check a.swift","verifyPrompt":"verify it","gateCommit":true}
        """)
        #expect(proposal.disposition == .parallel)
        #expect(proposal.targetFiles == ["a.swift"])
        #expect(proposal.parallelPrompt == "check a.swift")
    }

    @Test("JSON wrapped in prose is still parsed")
    func jsonInProse() async {
        let proposal = await assess("""
        I think this is safe: {"disposition":"inline","reason":"needs the main flow","gateCommit":false} done.
        """)
        #expect(proposal.disposition == .inline)
        #expect(!proposal.gateCommit)
    }

    @Test("an unknown disposition defers")
    func unknownDisposition() async {
        let proposal = await assess(#"{"disposition":"launch_rocket","reason":"x"}"#)
        #expect(proposal.disposition == .deferToCheckpoint)
        #expect(proposal.deferTrigger == .afterMainTurn)
    }

    @Test("a model failure defers")
    func modelFailure() async {
        let proposal = await assess(nil)
        #expect(proposal.disposition == .deferToCheckpoint)
        // Падение планировщика не оставляет директиву без условия
        // (owner 2026-12-13): чекпоинт исполнит её без нового планирования.
        #expect(proposal.deferTrigger == .afterMainTurn)
    }

    @Test("a parallel proposal with overlapping files is clamped to defer")
    func overlapClamped() async {
        let proposal = await assess(
            #"{"disposition":"parallel","reason":"looks independent","targetFiles":["/p/a.swift"]}"#,
            touched: ["/p/a.swift"])
        #expect(proposal.disposition == .deferToCheckpoint)
        #expect(proposal.conflictFiles == ["/p/a.swift"])
    }

    @Test("critical directive waits for the main flow, never runs in parallel (owner 2026-12-13)")
    func criticalClamped() async {
        let proposal = await assess(
            #"{"disposition":"parallel","reason":"sure","targetFiles":[]}"#,
            taskText: "сбрось базу данных")
        #expect(proposal.disposition == .deferToCheckpoint)
        #expect(proposal.deferTrigger == .afterMainTurn)
    }

    @Test("paths are length- and count-clamped")
    func pathClamping() {
        let long = String(repeating: "a", count: 900) + ".swift"
        let many = (0...150).map { "\"f\($0).swift\"" }.joined(separator: ",")
        let parsed = OrchestratorIntakePlanner.parse(
            "{\"disposition\":\"parallel\",\"targetFiles\":[\"\(long)\",\(many)]}")
        #expect(parsed?.targetFiles.count == OrchestratorIntakePlanner.maxTargetFiles)
        #expect(parsed?.targetFiles.contains { $0.count == OrchestratorIntakePlanner.maxPathLength } == true)
    }
}
