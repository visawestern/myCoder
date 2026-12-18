import Foundation
import Testing
import MyCoderTestSupport

/// Книга улучшений, п. 4.2: в production-коде остаётся не больше пяти
/// `@unchecked Sendable`, каждое обосновано и покрыто тестом. Сейчас их три;
/// список закрытый — новое исключение не появится незамеченным.
@Suite("Исключения @unchecked Sendable (книга, п. 4.2)")
struct UncheckedSendableRatchetTests {

    /// Разрешённые исключения: тип → файл его теста (от корня репозитория).
    static let allowed: [String: String] = [
        "DatabaseManager": "myCoder/StorageTests/DatabaseManagerConcurrencyTests.swift",
        "DeadlineTimer": "myCoder/ServicesExecutionTests/DeadlineTimerConcurrencyTests.swift",
        "StdioMCPSession": "myCoder/ServicesTests/StdioMCPSessionConcurrencyTests.swift"
    ]

    /// Объявления `@unchecked Sendable` в исходниках: имя типа → текст doc-комментария над ним.
    static func declarations() throws -> [String: String] {
        let pattern = try NSRegularExpression(
            pattern: #"^\s*(?:[a-z]+\s+)*(?:class|struct|enum|extension)\s+(\w+)[^{\n]*@unchecked\s+Sendable"#)
        var found: [String: String] = [:]
        for (_, contents) in try RepoRoot.allSwiftSourceTexts(in: "myCoder/Sources") {
            let lines = contents.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                guard let match = pattern.firstMatch(in: line, range: range),
                      let nameRange = Range(match.range(at: 1), in: line) else { continue }
                var doc: [String] = []
                var cursor = index - 1
                while cursor >= 0, lines[cursor].trimmingCharacters(in: .whitespaces).hasPrefix("///") {
                    doc.insert(lines[cursor], at: 0)
                    cursor -= 1
                }
                found[String(line[nameRange])] = doc.joined(separator: "\n")
            }
        }
        return found
    }

    @Test("Список исключений закрыт и не длиннее пяти")
    func onlyAllowedExceptions() throws {
        let names = Set(try Self.declarations().keys)
        #expect(names == Set(Self.allowed.keys),
                "@unchecked Sendable вне списка: \(names.subtracting(Self.allowed.keys).sorted()); убранные: \(Set(Self.allowed.keys).subtracting(names).sorted())")
        #expect(names.count <= 5)
    }

    @Test("Каждое исключение обосновано в doc-комментарии и имеет тест")
    func everyExceptionIsJustifiedAndTested() throws {
        let declarations = try Self.declarations()
        for (name, testPath) in Self.allowed {
            let doc = declarations[name] ?? ""
            #expect(doc.contains("Книга, п. 4.2"), "\(name): нет обоснования исключения")
            #expect(doc.contains((testPath as NSString).lastPathComponent.replacingOccurrences(of: ".swift", with: "")),
                    "\(name): doc-комментарий не называет свой тест")
            let testFile = RepoRoot.url.appendingPathComponent(testPath).path
            #expect(FileManager.default.fileExists(atPath: testFile), "\(name): нет файла теста \(testPath)")
        }
    }
}
