import Testing
import Foundation
@testable import MyCoderCore

@Suite("Разбор карточки одобрения (владелец 17.12)")
struct ApprovalMessageLogicTests {

    private let message = """
    Tool: run_command
    Action: Run a shell command on this machine.
    Location: Working directory: /Users/apple/projects/x
    Parameters:
      - background = true
      - command = python3 -m http.server 8765 --bind 127.0.0.1
    Effect: The access level asks before commands: this is a permission check, not a danger verdict.
    """

    @Test("Инструмент вынесен отдельно и крупно")
    func toolParsed() {
        #expect(ApprovalMessageLogic.parse(message).tool == "run_command")
    }

    @Test("Параметры вызова разобраны в таблицу ключ → значение")
    func parametersParsed() {
        let detail = ApprovalMessageLogic.parse(message)
        #expect(detail.parameters.map(\.label) == ["background", "command"])
        #expect(detail.parameters.map(\.value) == [
            "true", "python3 -m http.server 8765 --bind 127.0.0.1"
        ])
        #expect(detail.parameters.allSatisfy { $0.isParameter })
    }

    @Test("Пояснения остаются строками, Tool не дублируется")
    func rowsParsed() {
        let detail = ApprovalMessageLogic.parse(message)
        #expect(detail.rows.map(\.label) == ["Action", "Location", "Effect"])
        #expect(detail.rows[1].value == "Working directory: /Users/apple/projects/x")
        #expect(!detail.rows.contains { $0.label == "Tool" })
    }

    @Test("Многострочное значение команды не теряется")
    func multilineParameter() {
        let detail = ApprovalMessageLogic.parse("""
        Tool: run_command
        Parameters:
          - command = echo one
        echo two
        Effect: runs.
        """)
        #expect(detail.parameters.count == 1)
        #expect(detail.parameters[0].value == "echo one\necho two")
        #expect(detail.rows.map(\.label) == ["Effect"])
    }

    @Test("Пустой и свободный текст не теряется")
    func freeText() {
        let detail = ApprovalMessageLogic.parse("просто строка без метки")
        #expect(detail.tool == nil)
        #expect(detail.rows == [ApprovalMessageRow(label: "", value: "просто строка без метки", isParameter: false)])
        #expect(ApprovalMessageLogic.parse("").rows.isEmpty)
    }
}
