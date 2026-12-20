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
    static let ceiling = 643

    @Test("Число try? в исходниках не растёт")
    func noGrowth() throws {
        var count = 0
        for (_, contents) in try RepoRoot.allSwiftSourceTexts(in: "myCoder/Sources") {
            count += contents.components(separatedBy: "try?").count - 1
        }
        #expect(count <= Self.ceiling,
                "try? стало \(count) больше потолка \(Self.ceiling): обработай ошибку явно (do/catch с логом или проброс)")
    }

    /// Книга, п. 5.1 (аудит 18.12): в слое хранения `try?` нет совсем —
    /// ошибка возвращается вызывающему или обрабатывается явно (`do/catch`
    /// с пояснением допустимого отсутствия данных, `AppLog.attempt` с логом).
    @Test("В Storage нет try?")
    func storageHasNoTryQuestion() throws {
        var found: [String] = []
        for (path, contents) in try RepoRoot.allSwiftSourceTexts(in: "myCoder/Sources/Storage") {
            for (index, line) in contents.components(separatedBy: "\n").enumerated() where line.contains("try?") {
                found.append("\((path as NSString).lastPathComponent):\(index + 1)")
            }
        }
        #expect(found.isEmpty, "try? в Storage: \(found.joined(separator: ", "))")
    }
}
