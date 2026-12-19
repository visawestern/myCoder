import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Книга улучшений, п. 5.1: ошибки не исчезают молча. Механический ратчет:
/// число `try?` в production-исходниках только уменьшается. Заменил `try?`
/// на do/catch с логом или пробросом — снизь потолок.
@Suite("Ратчет try? (книга, п. 5.1)")
struct TryQuestionRatchetTests {

    /// Текущее число `try?` в myCoder/Sources. Только вниз.
    static let ceiling = 889

    /// Потолок `try?` в Storage: каждое оставшееся — осознанный best-effort.
    static let storageCeiling = 14

    @Test("Число try? в исходниках не растёт")
    func noGrowth() throws {
        var count = 0
        for (_, contents) in try RepoRoot.allSwiftSourceTexts(in: "myCoder/Sources") {
            count += contents.components(separatedBy: "try?").count - 1
        }
        #expect(count <= Self.ceiling,
                "try? стало \(count) больше потолка \(Self.ceiling): обработай ошибку явно (do/catch с логом или проброс)")
    }

    /// Книга, п. 5.1 (аудит 18.12): общий потолок не видит слой хранения.
    /// В Storage каждый `try?` стоит на строке с `// best-effort: <причина>`,
    /// а их число не растёт.
    @Test("try? в Storage только с пометкой best-effort и не больше потолка")
    func storageTryIsExplained() throws {
        var total = 0
        var unexplained: [String] = []
        for (path, contents) in try RepoRoot.allSwiftSourceTexts(in: "myCoder/Sources/Storage") {
            for (index, line) in contents.components(separatedBy: "\n").enumerated() {
                let hits = line.components(separatedBy: "try?").count - 1
                guard hits > 0 else { continue }
                total += hits
                if !line.contains("// best-effort:") {
                    unexplained.append("\((path as NSString).lastPathComponent):\(index + 1)")
                }
            }
        }
        #expect(unexplained.isEmpty, "try? без «// best-effort: причина»: \(unexplained.joined(separator: ", "))")
        #expect(total <= Self.storageCeiling, "try? в Storage стало \(total), потолок \(Self.storageCeiling)")
    }
}
