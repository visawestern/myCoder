import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F01: таблица без ведущей `|` зацикливала парсер на
/// главном потоке, и чат с таким ответом модели вешал приложение.
@MainActor
@Suite("Markdown — таблицы без ведущей вертикальной черты")
struct MarkdownTableWithoutLeadingPipeTests {

    @Test("Таблица без ведущей | разбирается и парсер завершается")
    func tableWithoutLeadingPipeTerminates() {
        let text = "Name | Value\n-----|------\nalpha | 1\nbeta | 2\n\nAfter"
        let blocks = MarkdownDocumentParser.parse(text)
        #expect(blocks == [
            .table([["Name", "Value"], ["alpha", "1"], ["beta", "2"]]),
            .paragraph("After")
        ])
    }

    @Test("Таблица с ведущей | разбирается как раньше")
    func tableWithLeadingPipeUnchanged() {
        let text = "| A | B |\n|---|---|\n| 1 | 2 |"
        let blocks = MarkdownDocumentParser.parse(text)
        #expect(blocks == [.table([["A", "B"], ["1", "2"]])])
    }

    @Test("Таблица заканчивается на строке без ячеек")
    func tableStopsAtPlainLine() {
        let text = "A | B\n--|--\n1 | 2\nplain text"
        let blocks = MarkdownDocumentParser.parse(text)
        #expect(blocks == [
            .table([["A", "B"], ["1", "2"]]),
            .paragraph("plain text")
        ])
    }
}
