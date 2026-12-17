import Foundation
import Testing
@testable import MyCoderCore

/// Все ветви `WebToolSchemaValidator`: requiredArguments по каждому инструменту
/// и три специальные проверки (ask_user / read_symbol / lsp). Чистая логика.
@Suite("Валидатор схемы web-тулов — все ветви")
struct WebToolSchemaValidatorEdgeTests {

    @Test("requiredArguments: таблица обязательных ключей для всех инструментов")
    func requiredArgumentsTable() {
        let expected: [WebEmulatedTool: [String]] = [
            .readFile: ["path"],
            .writeFile: ["path", "content"],
            .appendFile: ["path", "content"],
            .editFile: ["path", "old", "new"],
            .grep: ["pattern"],
            .runCommand: ["command"],
            .gitCheckout: ["branch"],
            .gitCommit: ["message"],
            .codeSearch: ["query"],
            .webFetch: ["url"],
            .browserFetch: ["url"],
            .webSearch: ["query"],
            .todoWrite: ["todos"],
            .task: ["description", "prompt"],
            .taskCreate: ["content"],
            .taskUpdate: ["id"],
            .lsp: ["operation"],
            .listDir: [], .gitStatus: [], .gitDiff: [], .gitLog: [], .gitBranch: [],
            .gitPush: [], .gitPull: [], .gitInit: [], .glob: [], .todoRead: [], .taskList: [],
            .skill: [], .readSymbol: [], .askUser: [],
            .waitBackground: ["id"], .listBackground: []
        ]
        for tool in WebEmulatedTool.allCases {
            #expect(WebToolSchemaValidator.requiredArguments(for: tool) == expected[tool],
                    "requiredArguments для \(tool.rawValue)")
        }
    }

    @Test("violation: пропущенный обязательный ключ называет инструмент и ключ")
    func violationMissingRequired() {
        let text = WebToolSchemaValidator.violation(for: .readFile, arguments: ["path": "  "])
        #expect(text?.contains("path") == true)
        #expect(text?.contains("read_file") == true)
        #expect(WebToolSchemaValidator.violation(for: .writeFile, arguments: ["path": "p"])?.contains("content") == true)
        #expect(WebToolSchemaValidator.violation(for: .editFile, arguments: ["path": "p", "old": "o"])?.contains("new") == true)
    }

    @Test("askUserViolation: questions / question+options / пусто")
    func askUserBranches() {
        #expect(WebToolSchemaValidator.askUserViolation(["questions": "[…]"]) == nil)
        #expect(WebToolSchemaValidator.askUserViolation(["question": "q", "options": "a|b"]) == nil)
        let empty = WebToolSchemaValidator.askUserViolation(["question": "q"])
        #expect(empty?.contains("ask_user") == true)
        #expect(WebToolSchemaValidator.violation(for: .askUser, arguments: ["questions": "[…]"]) == nil)
    }

    @Test("readSymbolViolation: id ИЛИ path+name")
    func readSymbolBranches() {
        #expect(WebToolSchemaValidator.readSymbolViolation(["id": "s1"]) == nil)
        #expect(WebToolSchemaValidator.readSymbolViolation(["path": "a.swift", "name": "foo"]) == nil)
        let bad = WebToolSchemaValidator.readSymbolViolation(["path": "a.swift"])
        #expect(bad?.contains("read_symbol") == true)
        #expect(WebToolSchemaValidator.violation(for: .readSymbol, arguments: ["id": "s1"]) == nil)
    }

    @Test("lspViolation: закрытый набор операций, регистр и пробелы")
    func lspBranches() {
        for op in WebToolSchemaValidator.lspOperations {
            #expect(WebToolSchemaValidator.lspViolation(["operation": op]) == nil)
        }
        #expect(WebToolSchemaValidator.lspViolation(["operation": "  HOVER "]) == nil)
        let bad = WebToolSchemaValidator.lspViolation(["operation": "explode"])
        #expect(bad?.contains("explode") == true)
        #expect(WebToolSchemaValidator.violation(for: .lsp, arguments: [:])?.contains("operation") == true)
        #expect(WebToolSchemaValidator.violation(for: .lsp, arguments: ["operation": "hover"]) == nil)
    }

    @Test("violation: валидный вызов возвращает nil")
    func violationValidReturnsNil() {
        #expect(WebToolSchemaValidator.violation(for: .listDir, arguments: [:]) == nil)
        #expect(WebToolSchemaValidator.violation(for: .grep, arguments: ["pattern": "foo"]) == nil)
    }

    @Test("isMissing: nil, пусто, пробелы, значение")
    func isMissingBranches() {
        #expect(WebToolSchemaValidator.isMissing(nil))
        #expect(WebToolSchemaValidator.isMissing(""))
        #expect(WebToolSchemaValidator.isMissing("  \n "))
        #expect(!WebToolSchemaValidator.isMissing("value"))
    }
}
