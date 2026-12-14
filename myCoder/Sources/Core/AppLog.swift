import Foundation

/// Единый файловый лог приложения (шов S3 плана модулизации):
/// раньше жил только в `MyCoderAPIServer.appendLog`, из-за чего
/// нижние слои (Core/Storage) не могли писать в лог, не тянув
/// весь API-сервер. Теперь реализация здесь, в Core;
/// `MyCoderAPIServer.appendLog` — тонкая обёртка для старых вызовов.
package enum AppLog {
    /// - Input: текст сообщения.
    /// - Output: нет (побочный эффект — запись в файл).
    /// - What: формирует строку `[HH:mm:ss.SSS] message`, создаёт каталог
    ///   логов; если файл открывается — дописывает в конец, иначе
    ///   создаёт файл заново. Ошибки ввода-вывода молча игнорируются.
    /// - Dependencies: `MyCoderPaths.logFile`, `FileManager`, `FileHandle`.
    package static func append(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        if let data = line.data(using: .utf8) {
            let url = MyCoderPaths.logFile(
                name: "api-server.log",
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
