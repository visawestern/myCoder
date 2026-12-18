import Foundation
import MyCoderCore

/// Компактное хранение служебных данных проекта в основной базе.
/// Большие тексты (файловый индекс) и снапшоты сжимаются zlib; строки
/// метаданных остаются обычными колонками SQLite, поэтому выборки/удаление
/// проекта работают без чтения гигантского JSON-блоба.
package enum StorageCompression {
    /// - Input: `data` — исходные данные.
    /// - Output: сжатые zlib данные.
    /// - What: сжимает через NSData zlib.
    /// - Dependencies: `NSData.compressed`
    package static func compress(_ data: Data) -> Data? {
        AppLog.attempt("zlib compress \(data.count) bytes") {
            try (data as NSData).compressed(using: .zlib) as Data
        }
    }

    /// - Input: `data` — сжатые данные.
    /// - Output: разжатые данные.
    /// - What: разжимает zlib-данные обратно.
    /// - Dependencies: `NSData.decompressed`
    package static func decompress(_ data: Data) -> Data? {
        try? (data as NSData).decompressed(using: .zlib) as Data // best-effort: callers probe blobs that may be uncompressed; snapshots throw invalidMetadata on nil
    }

    /// - Input: `data` и порог `minimumBytes`.
    /// - Output: сжатая копия, только если меньше исходной, иначе nil.
    /// - What: выбирает компактное представление для БД.
    /// - Dependencies: `StorageCompression.compress`
    package static func compressed(_ data: Data, minimumBytes: Int = 256) -> Data? {
        guard data.count >= minimumBytes, let compressed = compress(data),
              compressed.count < data.count else { return nil }
        return compressed
    }
}
