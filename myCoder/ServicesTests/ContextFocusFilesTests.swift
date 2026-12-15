import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Фокусные файлы чата в точечном контексте")
struct ContextFocusFilesTests {

    private func entry(_ path: String, size: Int = 500) -> ContextBoardEntry {
        ContextBoardEntry(path: path, language: "swift", size: size, lastModified: 0,
                          symbols: [SymbolDeclaration(name: "Thing", kind: "type", line: 1)],
                          imports: [], doc: nil, searchTokens: [])
    }

    @Test("абсолютные и относительные пути приводятся к форме индекса, чужие отбрасываются")
    func normalizesToBoardPaths() {
        let board = ContextBoard(projectPath: "/proj", entries: [entry("Sources/A.swift"), entry("Sources/B.swift")],
                                 builtAt: Date())
        let paths = ContextFocusFiles.boardPaths(
            ["/proj/Sources/B.swift", "./Sources/A.swift", "/elsewhere/C.swift", "Sources/Gone.swift", "Sources/B.swift"],
            board: board, projectRoot: "/proj")
        #expect(paths == ["Sources/B.swift", "Sources/A.swift"])
    }

    @Test("не больше лимита")
    func respectsLimit() {
        let entries = (0..<10).map { entry("F\($0).swift") }
        let board = ContextBoard(projectPath: "/proj", entries: entries, builtAt: Date())
        let paths = ContextFocusFiles.boardPaths(entries.map(\.path), board: board, projectRoot: "/proj")
        #expect(paths.count == ContextFocusFiles.maxFiles)
    }

    @Test("последние файлы чата из вызовов инструментов — свежие первыми, без повторов и без list_dir")
    func recentFilesFromToolCalls() {
        var older = Message(role: .assistant, content: "")
        older.parts = [
            .toolCall(name: "read_file", args: "{\"path\":\"Sources/A.swift\"}", result: "ok", callID: "1"),
            .toolCall(name: "list_dir", args: "{\"path\":\"Sources\"}", result: "ok", callID: "2")
        ]
        var newer = Message(role: .assistant, content: "")
        newer.parts = [
            .toolCall(name: "edit_file", args: "{\"file_path\":\"Sources/B.swift\"}", result: "ok", callID: "3"),
            .toolCall(name: "read_file", args: "{\"path\":\"Sources/A.swift\"}", result: "ok", callID: "4")
        ]
        let files = ChatWorkStateService.recentFiles(in: [older, newer], limit: 8)
        #expect(files == ["Sources/A.swift", "Sources/B.swift"])
    }

    @Test("на «продолжай» компилятор вкладывает файлы, с которыми чат работал, и малый файл целиком")
    func compilerIncludesFocusFilesWholeWhenSmall() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lines = ["final class Aquarium {"] + (1...120).map { "    // line \($0)" } + ["    // TAIL_MARKER", "}"]
        let text = lines.joined(separator: "\n")
        try text.write(to: root.appendingPathComponent("Aquarium.swift"), atomically: true, encoding: .utf8)
        let board = ContextBoard(projectPath: root.path, entries: [
            ContextBoardEntry(path: "Aquarium.swift", language: "swift", size: text.utf8.count, lastModified: 0,
                              symbols: [SymbolDeclaration(name: "Aquarium", kind: "type", line: 1)],
                              imports: [], doc: nil, searchTokens: [])
        ], builtAt: Date())

        let pack = TurnContextCompiler.compile(
            message: "продолжай",
            board: board,
            projectRoot: root.path,
            focusFiles: ["Aquarium.swift"]
        )
        #expect(pack.manifest.included.contains("Aquarium.swift"))
        #expect(pack.text.contains("TAIL_MARKER"))
    }
}
