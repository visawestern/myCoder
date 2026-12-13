import Foundation

/// Компактное хранение служебных данных проекта в основной базе.
/// Большие тексты (файловый индекс) и снапшоты сжимаются zlib; строки
/// метаданных остаются обычными колонками SQLite, поэтому выборки/удаление
/// проекта работают без чтения гигантского JSON-блоба.
enum StorageCompression {
    static func compress(_ data: Data) -> Data? {
        try? (data as NSData).compressed(using: .zlib) as Data
    }

    static func decompress(_ data: Data) -> Data? {
        try? (data as NSData).decompressed(using: .zlib) as Data
    }

    static func compressed(_ data: Data, minimumBytes: Int = 256) -> Data? {
        guard data.count >= minimumBytes, let compressed = compress(data),
              compressed.count < data.count else { return nil }
        return compressed
    }
}
