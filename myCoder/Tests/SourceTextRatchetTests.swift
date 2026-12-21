import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Книга улучшений, п. 6.2: проверки «по исходникам» уходят, их число только
/// уменьшается. Поведенческий тест (вызов функции, рендер вью, поиск по
/// accessibilityIdentifier) ловит поломку, а grep по тексту кода — нет.
@Suite("Ратчет проверок по исходникам (книга, п. 6.2)")
struct SourceTextRatchetTests {

    /// Текущий потолок. Заменил source-проверку поведенческой — снизь число.
    /// Цель книги: не больше 20 вызовов, и только архитектурных.
    static let ceiling = 156
    /// Сколько вызовов остаётся архитектурным правилам в линтере.
    static let architectureAllowance = 20

    /// Каталоги тестовых целей, где ищется антипаттерн.
    static let testDirectories = [
        "myCoder/Tests", "myCoder/CoreTests", "myCoder/ServicesTests",
        "myCoder/StorageTests", "myCoder/LintTests", "myCoder/ManualTests",
        "myCoder/ServicesExecutionTests", "myCoder/ServicesLoggingTests",
    ]

    @Test("Число проверок через RepoRoot.sourceText не растёт")
    func noGrowth() throws {
        // Иголка собирается из двух частей, чтобы тест не считал сам себя.
        let needle = "RepoRoot." + "sourceText"
        var count = 0
        for directory in Self.testDirectories {
            let root = RepoRoot.url.appendingPathComponent(directory)
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                count += text.components(separatedBy: needle).count - 1
            }
        }
        #expect(count <= Self.ceiling,
                "проверок по исходникам \(count) больше потолка \(Self.ceiling): пиши поведенческий тест")
        #expect(Self.ceiling >= Self.architectureAllowance,
                "потолок не может опуститься ниже архитектурного минимума")
    }
}
