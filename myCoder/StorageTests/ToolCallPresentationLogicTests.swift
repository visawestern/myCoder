import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Tool call presentation")
struct ToolCallPresentationLogicTests {

    @Test("Parses escaped source content into real lines")
    func parsesEscapedSourceContent() {
        let args = #"{"content":"first line\nsecond line","path":"/tmp/Store.swift"}"#

        let sections = ToolCallPresentationLogic.argumentSections(from: args)

        #expect(sections.first(where: { $0.key == "content" })?.value == "first line\nsecond line")
        #expect(sections.first(where: { $0.key == "path" })?.value == "/tmp/Store.swift")
    }

    @Test("Builds a concise one-line title from tool arguments")
    func buildsConciseTitle() {
        let args = #"{"path":"/Users/test/Sources/Store.swift","content":"final class Store {}"}"#

        #expect(
            ToolCallPresentationLogic.title(name: "write", args: args)
                == "Writing Store.swift"
        )
    }

    @Test("Pretty prints nested JSON argument values")
    func prettyPrintsNestedJSON() {
        let args = #"{"query":{"limit":20,"role":"assistant"}}"#

        let sections = ToolCallPresentationLogic.argumentSections(from: args)

        #expect(sections.first?.value.contains("\"limit\" : 20") == true)
        #expect(sections.first?.value.contains("\"role\" : \"assistant\"") == true)
    }

    @Test("Split inspector summarizes repeated tools as numbered steps")
    func splitInspectorSummary() {
        let steps = [
            ToolCallInspectorStep(id: "1", name: "write", args: #"{"path":"src/userStore.ts"}"#, result: "ok"),
            ToolCallInspectorStep(id: "2", name: "write", args: #"{"path":"src/session.ts"}"#, result: "ok"),
            ToolCallInspectorStep(id: "3", name: "write", args: #"{"path":"src/preferences.ts"}"#, result: "ok"),
        ]

        #expect(ToolCallInspectorLogic.headerTitle(for: steps) == "Writing userStore.ts · 3 steps")
        #expect(ToolCallInspectorLogic.isComplete(steps))
    }

    @Test("Split inspector remains active while any step is unfinished")
    func splitInspectorActiveState() {
        let steps = [
            ToolCallInspectorStep(id: "1", name: "write", args: "{}", result: "ok"),
            ToolCallInspectorStep(id: "2", name: "write", args: "{}", result: nil),
        ]

        #expect(!ToolCallInspectorLogic.isComplete(steps))
    }

    @Test("Step with a stored but not-yet-loaded result counts as complete")
    func storedResultCountsAsComplete() {
        let steps = [
            ToolCallInspectorStep(
                id: "1",
                name: "write",
                args: "{}",
                result: nil,
                hasStoredResult: true
            ),
        ]
        #expect(ToolCallInspectorLogic.isComplete(steps))
    }

    @Test("Step with no result and no stored result stays incomplete")
    func noResultStaysIncomplete() {
        let steps = [
            ToolCallInspectorStep(
                id: "1",
                name: "write",
                args: "{}",
                result: nil,
                hasStoredResult: false
            ),
        ]
        #expect(!ToolCallInspectorLogic.isComplete(steps))
    }

    @Test("Активный тул живого хода раскрывается, завершённый — нет")
    func streamingToolAutoExpands() {
        let active = ToolCallInspectorStep(
            id: "1", name: "write", args: "{}", result: nil)
        let done = ToolCallInspectorStep(
            id: "1", name: "write", args: "{}", result: "ok")

        // Живой ход (isLive = !isFinished): текстовый стриминг может падать
        // между итерациями тулов, но шаг ещё пишется — спойлер активен.
        #expect(ToolCallInspectorLogic.isActive(isLive: true, steps: [active]))
        // Завершённый ход (история): незаконченный шаг сам не раскрывается.
        #expect(!ToolCallInspectorLogic.isActive(isLive: false, steps: [active]))
        // Шаг завершён при живом ходе — писать в спойлер закончили, он
        // закрывается сам (owner directive 2026-12-07).
        #expect(!ToolCallInspectorLogic.isActive(isLive: true, steps: [done]))
        #expect(!ToolCallInspectorLogic.isActive(isLive: true, steps: []))
    }

    @Test("Ошибочные результаты не подсвечиваются как успешные")
    func failedStepsAreNotSuccess() {
        let validation = ToolCallInspectorStep(
            id: "1", name: "grep", args: "{}",
            result: "validation error: incompleteJSON\nCorrect call syntax:\n```tool\ngrep {}\n```")
        let ok = ToolCallInspectorStep(
            id: "2", name: "grep", args: "{}", result: "path/a.rs:10: fn main")
        let pending = ToolCallInspectorStep(
            id: "3", name: "grep", args: "{}", result: nil)
        let storedOnly = ToolCallInspectorStep(
            id: "4", name: "grep", args: "{}", result: nil, hasStoredResult: true)

        #expect(ToolCallInspectorLogic.isFailed(validation))
        #expect(!ToolCallInspectorLogic.isFailed(ok))
        #expect(!ToolCallInspectorLogic.isFailed(pending))
        #expect(!ToolCallInspectorLogic.isFailed(storedOnly))
        #expect(ToolCallInspectorLogic.hasFailure([ok, validation]))
        #expect(!ToolCallInspectorLogic.hasFailure([ok, pending]))
        // Ошибка — терминальный результат: набор завершён, но не успешен.
        #expect(ToolCallInspectorLogic.isComplete([validation, ok]))
        #expect(ToolCallPresentationLogic.looksLikeToolError("error: missing branch"))
        #expect(!ToolCallPresentationLogic.looksLikeToolError("src/main.rs:42: error: typo in log"))
        #expect(!ToolCallPresentationLogic.looksLikeToolError(""))
    }

    @Test("copyText skips results that are not loaded yet")
    func copyTextSkipsUnloadedResults() {
        let steps = [
            ToolCallInspectorStep(
                id: "1",
                name: "write",
                args: #"{"path":"src/a.ts"}"#,
                result: "done",
                hasStoredResult: true
            ),
            ToolCallInspectorStep(
                id: "2",
                name: "read",
                args: #"{"path":"src/b.ts"}"#,
                result: nil,
                hasStoredResult: true
            ),
            ToolCallInspectorStep(
                id: "3",
                name: "read",
                args: #"{"path":"src/c.ts"}"#,
                result: nil,
                hasStoredResult: false
            ),
        ]
        let text = ToolCallInspectorLogic.copyText(for: steps)
        #expect(text.contains("done"))
        #expect(!text.contains("Result:done"))
        // Блоки Result для незагруженных шагов отсутствуют.
        #expect(text.components(separatedBy: "Result:").count == 2)
    }

    @Test("Single tool call keeps the compact mockup title")
    func splitInspectorSingleStepTitle() {
        let steps = [
            ToolCallInspectorStep(
                id: "1",
                name: "task",
                args: #"{"description":"✨ Доработать верстку"}"#,
                result: "ok"
            ),
        ]

        #expect(ToolCallInspectorLogic.headerTitle(for: steps) == "✨ Доработать верстку")
    }

    // MARK: - T1: plan tools keep their real name (user directive 2026-11-10)

    @Test("T1: todo_read shows its real name, not 'Reading file'")
    func todoReadKeepsRealName() {
        #expect(
            ToolCallPresentationLogic.title(name: "todo_read", args: "{}")
                == "todo_read · reads checklist + plan"
        )
    }

    @Test("T1: todo_read aliases (todoread/TodoRead/read_todos) show the same real header")
    func todoReadAliasesKeepRealName() {
        for alias in ["todoread", "TodoRead", "read_todos", "todo-read"] {
            #expect(
                ToolCallPresentationLogic.title(name: alias, args: "{}")
                    == "todo_read · reads checklist + plan"
            )
        }
    }

    @Test("T1: task_list shows its real name, not 'Running task'")
    func taskListKeepsRealName() {
        #expect(
            ToolCallPresentationLogic.title(name: "task_list", args: "{}")
                == "task_list · reads the step list"
        )
    }

    @Test("T1: todo_write names the tool and summarizes what it writes on one line")
    func todoWriteSummarizesChecklist() {
        let args = #"{"todos":[{"id":"1","content":"сделать X","status":"pending"},{"id":"2","content":"сделать Y","status":"pending"}]}"#
        #expect(
            ToolCallPresentationLogic.title(name: "todo_write", args: args)
                == "todo_write · writes checklist (2): сделать X"
        )
    }

    @Test("T1: todo_write without parsable items still shows its real name")
    func todoWriteWithoutItems() {
        #expect(
            ToolCallPresentationLogic.title(name: "todo_write", args: "not json")
                == "todo_write · writes the checklist"
        )
    }

    @Test("T1: task_create names the tool and shows the added step")
    func taskCreateShowsAddedStep() {
        #expect(
            ToolCallPresentationLogic.title(name: "task_create", args: #"{"content":"Шаг A","status":"pending"}"#)
                == "task_create · adds step: Шаг A"
        )
    }

    @Test("T1: task_update names the tool and shows step id and new status")
    func taskUpdateShowsStepAndStatus() {
        #expect(
            ToolCallPresentationLogic.title(name: "task_update", args: #"{"id":"3","status":"completed"}"#)
                == "task_update · step 3 → completed"
        )
        #expect(
            ToolCallPresentationLogic.title(name: "task_update", args: #"{"id":"7"}"#)
                == "task_update · step 7"
        )
    }

    @Test("T1: long multiline plan content is truncated to one line")
    func planContentTruncatedToOneLine() {
        let long = String(repeating: "очень длинный текст шага ", count: 20)
        let args = #"{"content":"первая строка\nвторая строка — "# + long + #""}"#
        let title = ToolCallPresentationLogic.title(name: "task_create", args: args)
        #expect(title.hasPrefix("task_create · adds step: первая строка"))
        #expect(!title.contains("\n"))
        #expect(title.hasSuffix("…"))
        #expect(title.count <= ToolCallPresentationLogic.planSummaryMaxWidth + "task_create · adds step: ".count + 1)
    }

    @Test("T1: non-plan tools keep their existing headers")
    func nonPlanToolsUnchanged() {
        #expect(ToolCallPresentationLogic.title(name: "read_file", args: #"{"path":"/a/README.md"}"#) == "Reading README.md")
        #expect(ToolCallPresentationLogic.title(name: "write", args: #"{"path":"/a/main.swift"}"#) == "Writing main.swift")
        #expect(ToolCallPresentationLogic.title(name: "task", args: #"{"description":"✨ Доработать верстку"}"#) == "✨ Доработать верстку")
    }

// MARK: - Раскрытие спойлеров: прежние UserDefaults-тесты удалены вместе
// с ToolSpoilerState (owner report 2026-12-06: состояние переживала
// перезапуск и было одно на сообщение). Новое правило и хранилище
// покрыты ChatSpoilerStateLogicTests.
}
