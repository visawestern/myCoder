import Foundation

/// The shared `smartsend.log` writer used by SmartSend, FallbackRouter and
/// DirectWebAPIClient.
///
/// The three loggers each appended to the file forever (audit 2026-12-11,
/// F49). Now the file is rotated once it passes `maxBytes`: the current
/// file becomes `smartsend.log.1` (replacing the older one), so at most two
/// files of that size exist.
package enum SmartSendLogFile {
    /// Rotation threshold: 5 MB.
    package static let maxBytes: UInt64 = 5 * 1024 * 1024

    /// - Input: an already formatted message (logger prefix included).
    /// - Output: none.
    /// - What: stamps the time and appends one line, rotating first when
    ///   the file is over `maxBytes`.
    /// - Dependencies: `MyCoderPaths.logFile`, `append(_:to:maxBytes:)`.
    package static func write(_ formatted: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: Date()))] \(formatted)\n"
        let url = MyCoderPaths.logFile(
            name: "smartsend.log",
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        append(line, to: url, maxBytes: maxBytes)
    }

    /// - Input: the line, the log file URL, the rotation threshold.
    /// - Output: none (logging is best effort and never throws).
    /// - What: moves an over-size file to `<name>.1`, then appends the line.
    /// - Dependencies: FileManager, FileHandle.
    package static func append(_ line: String, to url: URL, maxBytes: UInt64) {
        guard let data = line.data(using: .utf8) else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
           size >= maxBytes {
            let previous = url.appendingPathExtension("1")
            try? fileManager.removeItem(at: previous)
            try? fileManager.moveItem(at: url, to: previous)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? data.write(to: url)
        }
    }
}
