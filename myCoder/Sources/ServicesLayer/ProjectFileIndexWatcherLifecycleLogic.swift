import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectFileIndexWatcherLifecycleLogic {
    /// - Input: старый и новый путь проекта.
    /// - Output: true, если канонические пути различаются.
    /// - What: решает, нужен ли перезапуск watcher при смене проекта.
    /// - Dependencies: `canonical`.
    package static func shouldRestart(oldProjectPath: String?, newProjectPath: String?) -> Bool {
        canonical(oldProjectPath) != canonical(newProjectPath)
    }

    /// - Input: путь или nil.
    /// - Output: стандартизованный путь или nil для пустого.
    /// - What: приводит путь к канонической форме для сравнения.
    /// - Dependencies: `URL.standardizedFileURL`.
    private static func canonical(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
