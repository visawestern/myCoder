import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Сводка файлов для вердикта диспетчера директив")
struct IntakeContextSummaryLogicTests {

    private func entry(_ path: String, symbols: [SymbolDeclaration]) -> ContextBoardEntry {
        ContextBoardEntry(path: path, language: "swift", size: 1_000, lastModified: 0,
                          symbols: symbols, imports: [], doc: nil, searchTokens: [])
    }

    @Test("директива находит свой файл и символ с номером строки")
    func ranksMatchingFile() {
        let board = ContextBoard(projectPath: "/p", entries: [
            entry("Sources/UserStore.swift", symbols: [SymbolDeclaration(name: "UserStore", kind: "type", line: 3)]),
            entry("Sources/Other.swift", symbols: [SymbolDeclaration(name: "Other", kind: "type", line: 1)])
        ], builtAt: Date())
        let summary = IntakeContextSummaryLogic.summary(board: board, query: "почини UserStore")
        #expect(summary?.contains("Sources/UserStore.swift (UserStore:3)") == true)
        #expect(summary?.contains("Other.swift") == false)
    }

    @Test("без совпадений сводки нет — диспетчер не получает шум")
    func noMatchGivesNil() {
        let board = ContextBoard(projectPath: "/p", entries: [
            entry("Sources/Other.swift", symbols: [SymbolDeclaration(name: "Other", kind: "type", line: 1)])
        ], builtAt: Date())
        #expect(IntakeContextSummaryLogic.summary(board: board, query: "почини UserStore") == nil)
    }

    @Test("не больше восьми файлов и трёх символов на файл")
    func respectsCaps() {
        let symbols = (1...6).map { SymbolDeclaration(name: "loadUser\($0)", kind: "func", line: $0) }
        let entries = (0..<12).map { entry("Sources/F\($0).swift", symbols: symbols) }
        let board = ContextBoard(projectPath: "/p", entries: entries, builtAt: Date())
        let summary = IntakeContextSummaryLogic.summary(board: board, query: "loadUser") ?? ""
        let fileLines = summary.split(separator: "\n").dropFirst()
        #expect(fileLines.count == IntakeContextSummaryLogic.maxFiles)
        #expect(fileLines.allSatisfy { $0.components(separatedBy: ":").count - 1 <= IntakeContextSummaryLogic.maxSymbolsPerFile })
    }
}
