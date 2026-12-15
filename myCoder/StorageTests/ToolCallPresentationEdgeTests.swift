import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Непокрытые ветви `ToolCallPresentationLogic`: task_create/task_update без
///部分 полей, planItems из dict-ключа, числовые значения, formattedResult и
/// NSNull. Чистая логика, без UI.
@Suite("Презентация tool-call — граничные ветви")
struct ToolCallPresentationEdgeTests {

    @Test("task_create: без content — дефолтный заголовок")
    func taskCreateWithoutContent() {
        let title = ToolCallPresentationLogic.planToolTitle(name: "task_create", args: #"{"other":"x"}"#)
        #expect(title?.contains("adds a plan step") == true)
    }

    @Test("task_update: id+status / id+content / только id / только status / почти пусто")
    func taskUpdateCombinations() {
        let both = ToolCallPresentationLogic.planToolTitle(
            name: "task_update", args: #"{"id":"s1","status":"done"}"#)
        #expect(both?.contains("s1") == true && both?.contains("done") == true)

        let withContent = ToolCallPresentationLogic.planToolTitle(
            name: "task_update", args: #"{"id":"s2","content":"new body"}"#)
        #expect(withContent?.contains("s2") == true && withContent?.contains("new body") == true)

        let onlyID = ToolCallPresentationLogic.planToolTitle(
            name: "task_update", args: #"{"id":"s3"}"#)
        #expect(onlyID?.contains("s3") == true)

        let onlyStatus = ToolCallPresentationLogic.planToolTitle(
            name: "task_update", args: #"{"status":"active"}"#)
        #expect(onlyStatus?.contains("active") == true)

        let empty = ToolCallPresentationLogic.planToolTitle(name: "task_update", args: "{}")
        #expect(empty?.contains("updates a plan step") == true)
    }

    @Test("todo_write: items из dict-ключа todos")
    func todoWriteDictKeyItems() {
        let args = #"{"todos":[{"content":"first"}]}"#
        let title = ToolCallPresentationLogic.planToolTitle(name: "todo_write", args: args)
        #expect(title?.contains("first") == true)
    }

    @Test("planValue: числовые значения")
    func planValueNumbers() {
        let args = #"{"todos":[{"content":"step","status":5,"id":7}]}"#
        let title = ToolCallPresentationLogic.planToolTitle(name: "todo_write", args: args)
        #expect(title?.contains("step") == true)
    }

    @Test("formattedResult: не-JSON остаётся как есть, JSON форматируется")
    func formattedResultBranches() {
        #expect(ToolCallPresentationLogic.formattedResult("plain text") == "plain text")
        let formatted = ToolCallPresentationLogic.formattedResult(#"{"b":2,"a":1}"#)
        #expect(formatted.contains("\n"))
        #expect(formatted.contains("\"a\""))
    }

    @Test("argumentSections: не-JSON аргумент даёт секцию value")
    func argumentSectionsNonJSON() {
        let sections = ToolCallPresentationLogic.argumentSections(from: "not json")
        #expect(sections.count == 1)
        #expect(sections[0].key == "value")
        #expect(sections[0].value == "not json")
    }

    @Test("title: числовые и null значения аргументов")
    func titleWithNumberAndNull() {
        let t1 = ToolCallPresentationLogic.title(name: "grep", args: #"{"pattern":42}"#)
        #expect(!t1.isEmpty)
        let t2 = ToolCallPresentationLogic.title(name: "grep", args: #"{"pattern":null}"#)
        #expect(!t2.isEmpty)
    }
}
