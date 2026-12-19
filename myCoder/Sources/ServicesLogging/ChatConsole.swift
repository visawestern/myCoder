import Foundation

/// Диагностика одного окружения: память для живого UI и, если указан,
/// файловый хвост, общий для записи и чтения истории этого окружения.
package struct ChatConsole: Sendable {
    package let store: GenerationLogStore
    private let fileSink: ChatConsoleFileSink?

    /// - Input: уже созданное хранилище; отдельный файловый приёмник для
    ///   окружения или nil для консоли в памяти.
    /// - Output: один приёмник для записи, истории и открываемого файла.
    /// - What: связывает живой журнал с его необязательной персистентностью.
    /// - Dependencies: GenerationLogStore, ChatConsoleFileSink.
    package init(store: GenerationLogStore, fileSink: ChatConsoleFileSink? = nil) {
        self.store = store
        self.fileSink = fileSink
    }

    /// - Input: id чата и текст диагностической строки.
    /// - Output: none.
    /// - What: очищает строку, дописывает её в файл (если подключён) и
    ///   добавляет в живую консоль. Без чата событие не записывается.
    /// - Dependencies: ChatConsoleLog.sanitize, ChatConsoleFileSink.append.
    package func record(_ sessionID: String?, _ text: String) async {
        guard let sessionID, !sessionID.isEmpty else { return }
        let line = ChatConsoleLog.sanitize(text)
        await fileSink?.append(sessionID: sessionID, line: line, date: Date())
        await store.log(sessionID: sessionID, line)
    }

    /// - Input: id открытого чата.
    /// - Output: none.
    /// - What: подгружает строки прошлых запусков в тот же живой журнал.
    /// - Dependencies: ChatConsoleHistory, файловый приёмник окружения.
    @MainActor
    package func loadPreviousRun(sessionID: String) async {
        guard let fileSink else { return }
        await ChatConsoleHistory.loadPreviousRun(
            sessionID: sessionID, store: store, sink: fileSink,
            maxLines: ChatConsoleHistory.maxLines, now: Date())
    }

    /// - Input: id чата.
    /// - Output: путь к файлу лога или nil для консоли без файла.
    /// - What: использует тот же файл, в который пишет record.
    /// - Dependencies: ChatConsoleFileSink.logURL.
    package func logURL(sessionID: String) -> URL? {
        fileSink?.logURL(sessionID: sessionID)
    }
}
