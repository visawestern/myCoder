import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProviderNameLogic {
    /// - Input: `raw` — желаемое имя; `fallback` — имя по умолчанию; `existing` — занятые имена.
    /// - Output: свободное имя: `raw` (или fallback) с суффиксом ` 2`, ` 3`, …
    /// - What: тримит имя, отбрасывает пустое в пользу fallback и разводит дубликаты.
    /// - Dependencies: нет.
    package static func resolvedName(_ raw: String, fallback: String, existing: [String]) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? fallback : trimmed
        let taken = Set(existing.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var index = 2
        while taken.contains("\(base) \(index)".lowercased()) {
            index += 1
        }
        return "\(base) \(index)"
    }
}
