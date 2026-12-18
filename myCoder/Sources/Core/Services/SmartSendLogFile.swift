import Foundation

/// The shared `smartsend.log` writer used by SmartSend, FallbackRouter and
/// DirectWebAPIClient.
///
/// The three loggers each appended to the file forever (audit 2026-12-11,
/// F49). Since audit 5.2 the actual capped ring lives in the shared `LogFile`;
/// this type only supplies the SmartSend filename and timestamp.
package enum SmartSendLogFile {
    /// Rotation threshold shared with the other application logs: 10 MB.
    package static let maxBytes: UInt64 = LogFile.maxBytes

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

    /// - Input: the line, the log file URL, the rotation threshold and the
    ///   shared budget (nil — the app logs folder that holds the file).
    /// - Output: none (logging is best effort and never throws).
    /// - What: delegates the capped ring, the shared 50 MB budget and the
    ///   append to the shared `LogFile`.
    /// - Dependencies: `LogFile.append`.
    package static func append(_ line: String, to url: URL, maxBytes: UInt64, budget: LogBudget? = nil) {
        LogFile.append(line, to: url, maxBytes: maxBytes, budget: budget)
    }
}
