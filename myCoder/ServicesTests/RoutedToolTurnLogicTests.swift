import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ход роутера с инструментами (владелец 2026-12-13): какие роли читают,
/// какие пишут, что получает исполнитель и когда ход идёт только текстом.
///
/// Входы: роли, транспорты и тексты в памяти. Выходы: решения чистой логики.
@Suite("Routed tool turn — stages, executor text, text-only fallback")
struct RoutedToolTurnLogicTests {

    private let cloud = RoleTransportKind.openAICompatible(baseURL: "https://x/v1", apiKey: "k", model: "m")

    @Test("Readers read, writers write, the final answer is skipped after a writer")
    func stages() {
        #expect(RoutedToolTurnLogic.stage(for: .planning, graphHasWriter: true)
                == .reader(tools: RoleToolAccess.readTools(for: .planning)))
        #expect(RoutedToolTurnLogic.stage(for: .research, graphHasWriter: true)
                == .reader(tools: RoleToolAccess.readTools(for: .research)))
        #expect(RoutedToolTurnLogic.stage(for: .dispatch, graphHasWriter: true) == .reader(tools: []))
        #expect(RoutedToolTurnLogic.stage(for: .execution, graphHasWriter: true) == .writer)
        #expect(RoutedToolTurnLogic.stage(for: .correction, graphHasWriter: true) == .writer)
        #expect(RoutedToolTurnLogic.stage(for: .review, graphHasWriter: true) == .reviewCycle)
        #expect(RoutedToolTurnLogic.stage(for: .finalResponse, graphHasWriter: true) == .skip)
        // Plan mode has no writer: the final answer still runs.
        #expect(RoutedToolTurnLogic.stage(for: .finalResponse, graphHasWriter: false) == .reader(tools: []))
    }

    @Test("Only an OpenAI-compatible executor runs the chat tool loop")
    func writerTarget() {
        #expect(RoutedToolTurnLogic.writerTarget(for: cloud)
                == .init(baseURL: "https://x/v1", apiKey: "k", model: "m"))
        #expect(RoutedToolTurnLogic.writerTarget(for: .mimoServe(model: "m", providerID: "p")) == nil)
        #expect(RoutedToolTurnLogic.writerTarget(for: .unresolved) == nil)
    }

    @Test("Text-only fallback only when the executor cannot use tools")
    func textOnlyReason() {
        #expect(RoutedToolTurnLogic.textOnlyReason(agentMode: .build, executionKind: cloud) == nil)
        #expect(RoutedToolTurnLogic.textOnlyReason(agentMode: .plan, executionKind: .unresolved) == nil)
        #expect(RoutedToolTurnLogic.textOnlyReason(agentMode: .build, executionKind: .acp(baseURL: "u", apiKey: "k", model: "m"))
                == RoutedToolTurnLogic.textOnlyNote)
        var off = ModelRoutingConfiguration(mode: .perRole)
        off.rolesUseTools = false
        #expect(!RoutedToolTurnLogic.toolsEnabled(off))
        #expect(RoutedToolTurnLogic.toolsEnabled(ModelRoutingConfiguration(mode: .perRole)))
    }

    @Test("The executor gets the same context plus the plan and the research")
    func executorText() {
        let text = RoutedToolTurnLogic.executorText(
            modelText: "CONTEXT + ask",
            artifacts: [.planning: "1. edit a.swift", .research: "a.swift has foo()", .dispatch: "{}"]
        )
        #expect(text.hasPrefix("CONTEXT + ask"))
        #expect(text.contains("1. edit a.swift"))
        #expect(text.contains("a.swift has foo()"))
        #expect(!text.contains("{}"))
        // Nothing to add: the context is passed as is.
        #expect(RoutedToolTurnLogic.executorText(modelText: "ask", artifacts: [:]) == "ask")
    }

    @Test("Correction gets the findings and the executor's report")
    func correctionText() {
        let text = RoutedToolTurnLogic.correctionText(
            modelText: "ask", executionReport: "changed a.swift", findings: ["test missing", "typo"]
        )
        #expect(text.contains("changed a.swift"))
        #expect(text.contains("1. test missing"))
        #expect(text.contains("2. typo"))
    }

    @Test("A model error in the writer is detected, a normal answer is not")
    func writerFailed() {
        #expect(RoutedToolTurnLogic.writerFailed(messageText: "Local model error: 429"))
        #expect(!RoutedToolTurnLogic.writerFailed(messageText: "Done: edited a.swift"))
    }

    @Test("Journal entry records error or result honestly")
    func journal() {
        let assignment = ModelAssignment(providerID: "p", modelID: "m")
        let ok = RoutedToolTurnLogic.journalEntry(
            role: .planning, assignment: assignment, sessionID: "s", startedAt: Date(),
            inputs: [.research, .dispatch], result: ModelRoleResult(text: "plan"), error: nil
        )
        #expect(ok.isCompleted)
        #expect(ok.result == "plan")
        #expect(ok.inputArtifacts == ["dispatch", "research"])
        let bad = RoutedToolTurnLogic.journalEntry(
            role: .execution, assignment: assignment, sessionID: "s", startedAt: Date(),
            inputs: [], result: nil, error: "boom"
        )
        #expect(!bad.isCompleted)
        #expect(bad.error == "boom")
    }
}
