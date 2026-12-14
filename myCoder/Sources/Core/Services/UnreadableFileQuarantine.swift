import Foundation

/// Keeps a settings file that could not be decoded.
///
/// A store that reads an unreadable file as "empty" and saves later would
/// overwrite the only copy of the user's data (goals, LSP registry). Moving
/// the file aside first keeps it for recovery (audit 2026-12-11, F29).
package enum UnreadableFileQuarantine {

    /// - Input: the file that failed to decode, a file manager and the
    ///   current time (for a unique name).
    /// - Output: the URL of the kept copy, or nil when nothing was moved.
    /// - What: renames `<name>` to `<name>.unreadable-<unix time>` next to it.
    /// - Dependencies: FileManager.
    @discardableResult
    package static func preserve(_ url: URL,
                         fileManager: FileManager = .default,
                         now: Date = Date()) -> URL? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let stamp = Int(now.timeIntervalSince1970)
        let kept = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).unreadable-\(stamp)")
        do {
            try fileManager.moveItem(at: url, to: kept)
            return kept
        } catch {
            return nil
        }
    }
}
