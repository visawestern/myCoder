import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectDeletionLogic {
    package static let defaultChunkSize = 128

    /// - Input: элементы и размер чанка.
    /// - Output: список чанков.
    /// - What: режет на куски; для неположительного размера отдаёт один чанк.
    /// - Dependencies: `defaultChunkSize`.
    package static func chunks<T>(for items: [T], chunkSize: Int = defaultChunkSize) -> [[T]] {
        guard chunkSize > 0 else { return items.isEmpty ? [] : [items] }
        var result: [[T]] = []
        var start = 0
        while start < items.count {
            let end = min(start + chunkSize, items.count)
            result.append(Array(items[start..<end]))
            start = end
        }
        return result
    }

    /// - Input: выполнено и всего.
    /// - Output: доля 0...1; 1 при total <= 0.
    /// - What: зажимает прогресс в границы.
    /// - Dependencies: нет.
    package static func progress(completed: Int, total: Int) -> Double {
        guard total > 0 else { return 1 }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    /// - Input: путь проекта.
    /// - Output: true, если путь непустой и не корень `/`.
    /// - What: защита от удаления данных в корне.
    /// - Dependencies: `URL.standardizedFileURL`.
    package static func canDeleteProjectData(at projectPath: String) -> Bool {
        let trimmed = projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path != "/"
    }
}
