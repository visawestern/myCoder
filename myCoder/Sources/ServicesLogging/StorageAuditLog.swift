import Foundation

import MyCoderCore
import MyCoderStorage
/// Storage audit log (plan Раздел 8 п.46): every registry operation
/// (create/archive/restore/delete/relink/reset) is appended to
/// `~/.mycoder/logs/storage-audit.log` so future "something appeared on its
/// own" reports can be diagnosed from real history instead of guesswork.
package enum StorageAuditLog {

    /// The log file location for a home directory.
    /// - Input: `homeDirectory` — URL
    /// - Output: URL
    /// - What: The log file location for a home directory.
    /// - Dependencies: `MyCoderPaths.logFile`
    package static func logURL(homeDirectory: URL) -> URL {
        MyCoderPaths.logFile(name: "storage-audit.log", homeDirectory: homeDirectory)
    }

    /// Append one timestamped audit line. Never rewrites existing entries.
    /// - Input: `action` — String, `detail` — String, `homeDirectory` — URL, `fileManager` — FileManager, `now` — Date,
    ///   `budget` — общий бюджет журналов (nil — папка логов этого `homeDirectory`)
    /// - Output: нет
    /// - What: Append one timestamped audit line. Never rewrites existing entries;
    ///   старейшие архивы уходят только по общему бюджету 50 МБ (книга, п. 5.2).
    /// - Dependencies: `FileManager`, `ISO8601DateFormatter`, `LogFile.appendThrowing`
    package static func append(action: String, detail: String, homeDirectory: URL,
                       fileManager: FileManager = .default, now: Date = Date(),
                       budget: LogBudget? = nil) throws {
        let url = logURL(homeDirectory: homeDirectory)
        let stamp = ISO8601DateFormatter().string(from: now)
        let line = "\(stamp)  [\(action)] \(detail)\n"
        try LogFile.appendThrowing(line, to: url, budget: budget, fileManager: fileManager)
    }
}
