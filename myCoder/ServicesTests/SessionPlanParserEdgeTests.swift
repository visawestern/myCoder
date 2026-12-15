import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `SessionPlanParser`: stage/numbered/ checkbox-парсинг,
/// статус cancelled, пустые todo и сообщения без parts. Строим сообщения
/// декодированием JSON (тип Decodable), как в существующей сюite.
@Suite("Парсер плана сессии — граничные ветви")
struct SessionPlanParserEdgeTests {

    private func response(_ json: String) throws -> MimoMessageResponse {
        try JSONDecoder().decode(MimoMessageResponse.self, from: Data(json.utf8))
    }

    // MARK: - fromMarkdown

    @Test("fromMarkdown: этапы (Этап/Step) дают шаги с первым inProgress")
    func stageLines() {
        let steps = SessionPlanParser.steps(fromMarkdown: """
        Этап 1: Domain
        Step 2: API layer
        """)
        #expect(steps.count == 2)
        #expect(steps[0].status == .inProgress)
        #expect(steps[1].status == .waiting)
        #expect(steps[0].title.contains("Domain"))
    }

    @Test("fromMarkdown: нумерованный список даёт шаги")
    func numberedLines() {
        let steps = SessionPlanParser.steps(fromMarkdown: """
        1. First task
        2. Second task
        """)
        #expect(steps.count == 2)
        #expect(steps[0].title == "First task")
        #expect(steps[0].status == .inProgress)
        #expect(steps[1].status == .waiting)
    }

    @Test("fromMarkdown: пустой номер и пустой чекбокс не дают шагов")
    func emptyTitlesIgnored() {
        let numbered = SessionPlanParser.steps(fromMarkdown: "1.   ")
        #expect(numbered.isEmpty)
        let checkbox = SessionPlanParser.steps(fromMarkdown: "- [x]   ")
        #expect(checkbox.isEmpty)
    }

    @Test("fromMarkdown: чекбокс + этап — статусы участников")
    func mixedChecklistAndStage() {
        let steps = SessionPlanParser.steps(fromMarkdown: """
        - [x] Done item
        - [ ] Todo item
        Этап 2: Next stage
        """)
        #expect(steps.count == 3)
        #expect(steps[0].status == .completed)
        #expect(steps[1].status == .waiting)
        #expect(steps[2].status == .waiting)
    }

    // MARK: - from(messages)

    @Test("from(messages): markdown из text-part возвращается как шаги")
    func markdownFromMessageParts() throws {
        let msg = try response(#"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"- [x] Plan A\n- [ ] Plan B"}]}"#)
        let steps = SessionPlanParser.steps(from: [msg])
        #expect(steps.count == 2)
        #expect(steps[0].title == "Plan A")
    }

    @Test("from(messages): сообщение без parts не ломает парсер")
    func messagesWithoutParts() throws {
        let msg = try response(#"{"info":{"role":"assistant"}}"#)
        #expect(SessionPlanParser.steps(from: [msg]).isEmpty)
    }

    @Test("from(messages): execution-marker сообщение без parts не ломает парсер")
    func executionMarkersWithoutParts() throws {
        let msg = try response(#"{"info":{"role":"assistant"}}"#)
        #expect(SessionPlanParser.steps(from: [msg]).isEmpty)
    }

    // MARK: - TodoWrite JSON

    @Test("fromTodoWriteJSON: cancelled → waiting, пустой content отбрасывается")
    func todoStatusesAndEmptyContent() {
        let json = """
        {"todos":[
          {"content":"Valid","status":"cancelled"},
          {"content":""},
          {"content":"Active","status":"active"}
        ]}
        """
        let steps = SessionPlanParser.steps(fromTodoWriteJSON: json)
        #expect(steps?.count == 2)
        #expect(steps?[0].title == "Valid")
        #expect(steps?[0].status == .waiting)
        #expect(steps?[1].status == .inProgress)
    }

    @Test("fromTodoWriteJSON: статусы done/inprogress/неизвестный")
    func todoOtherStatuses() {
        let json = """
        {"todos":[
          {"content":"A","status":"done"},
          {"content":"B","status":"inprogress"},
          {"content":"C","status":"mystery"}
        ]}
        """
        let steps = SessionPlanParser.steps(fromTodoWriteJSON: json)
        #expect(steps?[0].status == .completed)
        #expect(steps?[1].status == .inProgress)
        #expect(steps?[2].status == .waiting)
    }

    @Test("fromTodoWriteJSON: пустые todos → nil")
    func todoEmptyReturnsNil() {
        #expect(SessionPlanParser.steps(fromTodoWriteJSON: #"{"todos":[]}"#) == nil)
        #expect(SessionPlanParser.steps(fromTodoWriteJSON: "not json") == nil)
    }

    @Test("from(messages): TodoWrite без parts не даёт шагов, падаем к markdown")
    func todoWriteWithoutParts() throws {
        let msg = try response(#"{"info":{"role":"assistant"},"parts":[{"type":"tool-invocation","toolName":"TodoWrite","input":null}]}"#)
        #expect(SessionPlanParser.steps(from: [msg]).isEmpty)
    }
}
