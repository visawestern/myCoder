import Foundation

import MyCoderCore
import MyCoderStorage
package enum UsageDataSourcesLogic {
    /// - Input: `legacy` — точки старого источника; `projects` — точки по проектам.
    /// - Output: объединённый список, отсортированный по времени, провайдеру и модели.
    /// - What: склеивает источники и упорядочивает точки стабильно.
    /// - Dependencies: `UsageDataPoint`.
    package static func merge(
        legacy: [UsageDataPoint],
        projects: [[UsageDataPoint]]
    ) -> [UsageDataPoint] {
        (legacy + projects.flatMap { $0 }).sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            if $0.provider != $1.provider { return $0.provider < $1.provider }
            return $0.model < $1.model
        }
    }
}
