import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectFileIndexWatcherLogic {
    package static let debounceNanoseconds: UInt64 = 300_000_000

    /// - Input: изменённый путь и корень проекта.
    /// - Output: true, если изменение относится к индексу проекта.
    /// - What: проверяет вложенность в проект и отбрасывает app-data компоненты.
    /// - Dependencies: `MyCoderPaths.isAppDataPathComponent`.
    package static func shouldInvalidate(changedPath: String, projectPath: String) -> Bool {
        let changed = URL(fileURLWithPath: changedPath).standardizedFileURL.path
        let project = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        guard !project.isEmpty, changed == project || changed.hasPrefix(project + "/") else { return false }
        let relative = changed == project ? "" : String(changed.dropFirst(project.count + 1))
        if relative.split(separator: "/").contains(where: { MyCoderPaths.isAppDataPathComponent(String($0)) }) {
            return false
        }
        // Excluded (generated/media) trees are not indexed, so changes inside
        // them must not invalidate the index (e.g. a voice-runtime heartbeat
        // that touches `.voice-data` every second).
        if !relative.isEmpty, ProjectFileIndexLogic.shouldExclude(relativePath: relative) {
            return false
        }
        return true
    }

    /// - Input: пути события и активного проекта, поколения события и активного.
    /// - Output: true, если событие относится к активному проекту и свежему поколению.
    /// - What: защищает от устаревших событий watcher-а.
    /// - Dependencies: канонизация путей.
    package static func shouldApply(
        eventProjectPath: String,
        activeProjectPath: String,
        eventGeneration: UInt64,
        activeGeneration: UInt64
    ) -> Bool {
        eventGeneration == activeGeneration
            && URL(fileURLWithPath: eventProjectPath).standardizedFileURL.path
                == URL(fileURLWithPath: activeProjectPath).standardizedFileURL.path
    }
}
