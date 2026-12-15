import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Точечные тесты для файлов с 1–2 непокрытыми строками: computed-свойства,
/// enum-кейсы и защитные ветви. Чистая логика, без сети/UI.
@Suite("Почти полное покрытие — добиваем последние ветви")
struct NearFullCoverTests {

    @Test("LanguagePickerLogic.Row.accessibilityLabel")
    func languageRowLabel() {
        let rows = LanguagePickerLogic.rows(selected: .english)
        #expect(rows.first?.accessibilityLabel == "\(rows.first!.nativeName) language")
    }

    @Test("SessionGitTotals.formatted")
    func gitTotalsFormatted() {
        #expect(SessionGitTotals(additions: 3, deletions: 2).formatted == "+3 -2")
    }

    @Test("GitignoreEntryLogic.appendingEntry: уже покрыто — без изменений")
    func gitignoreAlreadyPresent() {
        for existing in [".mycoder", ".mycoder/", "/.mycoder", "/.mycoder/"] {
            #expect(GitignoreEntryLogic.appendingEntry(to: "node_modules\n\(existing)\n") == "node_modules\n\(existing)\n")
        }
        #expect(GitignoreEntryLogic.appendingEntry(to: nil).contains(".mycoder/"))
    }

    @Test("ProjectlessWriteLogic.requiresProject: канонические имена инструментов")
    func projectlessWrite() {
        #expect(ProjectlessWriteLogic.requiresProject(toolName: "write_file"))
        #expect(ProjectlessWriteLogic.requiresProject(toolName: "edit_file"))
        #expect(ProjectlessWriteLogic.requiresProject(toolName: "Edit"))
        #expect(!ProjectlessWriteLogic.requiresProject(toolName: "read_file"))
    }

    @Test("ToolCallSkipReason: все причины дают текст")
    func skipReasonTexts() {
        for reason in [ToolCallSkipReason.iterationLimit(5), .cancelled,
                       .malformedBlock("bad"), .awaitingApproval] {
            #expect(!reason.text.isEmpty)
        }
        let part = UnexecutedToolCallLogic.part(name: "grep", arguments: ["b": "2", "a": "1"],
                                                callID: "c1", reason: .cancelled)
        if case .toolCall(_, let args, let result, _) = part {
            #expect(args == "a=1 b=2")
            #expect(result?.contains("stopped") == true)
        }
    }

    @Test("GoalPromptBuilder: план с заметкой")
    func goalPromptWithNote() {
        let item = UserGoal.PlanItem(title: "Step", status: .todo, note: "details")
        let goal = UserGoal(title: "T", plan: [item])
        let prompt = GoalPromptBuilder.fullPrompt(goal: goal, language: .english)
        #expect(prompt.contains("Step"))
        #expect(prompt.contains("details"))
    }
}
