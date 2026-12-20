import Foundation
import Testing
@testable import MyCoderStorage

/// Книга, п. 5.1: разжатие не превращает повреждение в nil молча — оно
/// бросает ошибку, а вызывающий решает, допустим ли несжатый блоб.
@Suite("StorageCompression — ошибки разжатия видны вызывающему")
struct StorageCompressionTests {

    @Test("Сжатое разжимается обратно без потерь")
    func roundTrip() throws {
        let original = Data(String(repeating: "myCoder ", count: 100).utf8)
        let packed = try #require(StorageCompression.compress(original))
        #expect(try StorageCompression.decompress(packed) == original)
    }

    @Test("Не-zlib данные дают ошибку, а не nil")
    func garbageThrows() {
        #expect(throws: (any Error).self) {
            try StorageCompression.decompress(Data("plain text, not zlib".utf8))
        }
    }
}
