import Foundation

import MyCoderCore

/// Хвост текстового файла без чтения всего файла (книга, п. 7.2):
/// файл лога чата может весить десятки мегабайт, а консоли нужны только
/// последние строки. Чтение идёт порциями от конца, пока не набрано
/// нужное число переводов строки.
package enum LogTail {
    /// Порция чтения с конца файла по умолчанию.
    package static let defaultChunkSize = 64 * 1024

    /// Результат чтения хвоста.
    package struct Result: Equatable, Sendable {
        /// Последние строки в исходном порядке, без символа перевода строки.
        package let lines: [String]
        /// Сколько байт пришлось прочитать (для проверки «только хвост»).
        package let bytesRead: UInt64

        package init(lines: [String], bytesRead: UInt64) {
            self.lines = lines
            self.bytesRead = bytesRead
        }
    }

    /// - Input: файл, сколько строк нужно, размер порции чтения.
    /// - Output: не больше `maxLines` последних строк файла и число
    ///   прочитанных байт; бросает ошибку открытия/чтения файла.
    /// - What: читает порциями от конца, пока в прочитанном больше `maxLines`
    ///   переводов строки или не достигнуто начало; первая неполная строка
    ///   отбрасывается, пустая строка после последнего `\n` не считается.
    ///   Перевод строки (0x0A) не встречается внутри многобайтовых символов
    ///   UTF-8, поэтому разрез по нему не портит текст.
    /// - Dependencies: FileHandle.
    package static func read(_ url: URL, maxLines: Int, chunkSize: Int = defaultChunkSize) throws -> Result {
        guard maxLines > 0 else { return Result(lines: [], bytesRead: 0) }
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            do { try handle.close() } catch {
                // Файл открыт только на чтение: ошибка закрытия данных не теряет.
            }
        }
        let size = try handle.seekToEnd()
        let step = UInt64(max(1, chunkSize))
        var offset = size
        var chunks: [Data] = []
        var newlines = 0
        while offset > 0, newlines <= maxLines {
            let length = min(step, offset)
            offset -= length
            try handle.seek(toOffset: offset)
            let chunk = try handle.read(upToCount: Int(length)) ?? Data()
            newlines += chunk.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } }
            chunks.append(chunk)
        }
        var buffer = Data(capacity: chunks.reduce(0) { $0 + $1.count })
        for chunk in chunks.reversed() { buffer.append(chunk) }
        var segments = buffer.split(separator: 0x0A, omittingEmptySubsequences: false)
        if offset > 0, !segments.isEmpty { segments.removeFirst() }
        if segments.last?.isEmpty == true { segments.removeLast() }
        let lines = segments.suffix(maxLines).map { String(decoding: $0, as: UTF8.self) }
        return Result(lines: Array(lines), bytesRead: size - offset)
    }

    /// - Input: файлы от новейшего к старейшему (текущий лог, затем архив
    ///   после ротации), сколько строк нужно, размер порции.
    /// - Output: не больше `maxLines` последних строк по всем файлам в
    ///   хронологическом порядке и суммарно прочитанные байты.
    /// - What: следующий (более старый) файл читается, только если строк
    ///   не хватило; отсутствующий файл пропускается.
    /// - Dependencies: `read(_:maxLines:chunkSize:)`, FileManager.
    package static func read(files: [URL], maxLines: Int, chunkSize: Int = defaultChunkSize) throws -> Result {
        var lines: [String] = []
        var bytes: UInt64 = 0
        for url in files {
            let remaining = maxLines - lines.count
            guard remaining > 0 else { break }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let part = try read(url, maxLines: remaining, chunkSize: chunkSize)
            lines = part.lines + lines
            bytes += part.bytesRead
        }
        return Result(lines: lines, bytesRead: bytes)
    }
}

/// История консоли чата из прошлых запусков (книга, п. 7.2): при открытии
/// чата в консоль подгружается хвост `~/.mycoder/logs/chats/<id>.log` —
/// строки помечены `fromPreviousRun` и показываются с меткой «до перезапуска».
package enum ChatConsoleHistory {
    /// Сколько последних строк прошлых запусков показывает консоль.
    package static let maxLines = 2_000
    /// Длина штампа `dd.MM HH:mm:ss.SSS` в начале строки файла.
    private static let stampLength = 18

    /// - Input: id открытого чата.
    /// - Output: none.
    /// - What: один раз за запуск подгружает в общую консоль строки прошлых
    ///   запусков этого чата (чтение и разбор — не на главном потоке).
    /// - Dependencies: `GenerationLogStore.shared`, `ChatConsoleFileSink.shared`.
    @MainActor
    package static func loadPreviousRun(sessionID: String) async {
        await loadPreviousRun(sessionID: sessionID, store: GenerationLogStore.shared,
                              sink: ChatConsoleFileSink.shared, maxLines: maxLines, now: Date())
    }

    /// - Input: id чата, хранилище консоли, файловый хвост, лимит строк, «сейчас».
    /// - Output: none.
    /// - What: если история сессии ещё не запрошена — читает её вне главного
    ///   потока и ставит перед строками текущего запуска; ошибка чтения
    ///   показывается одной строкой ✗, а не роняет консоль.
    /// - Dependencies: `GenerationLogStore`, `readPreviousRun`, `L`.
    @MainActor
    package static func loadPreviousRun(sessionID: String, store: GenerationLogStore,
                                        sink: ChatConsoleFileSink, maxLines: Int, now: Date) async {
        guard store.beginHistoryLoad(sessionID: sessionID) else { return }
        let history: [GenerationLogEntry]
        do {
            history = try await readPreviousRun(sessionID: sessionID, sink: sink, maxLines: maxLines, now: now)
        } catch {
            let text = "✗ " + L.t("Console history could not be read: %@", error.localizedDescription)
            history = [GenerationLogEntry(date: now, text: text, fromPreviousRun: true)]
        }
        store.insertHistory(sessionID: sessionID, history)
    }

    /// - Input: id чата, файловый хвост, лимит строк, «сейчас».
    /// - Output: записи прошлых запусков в хронологическом порядке.
    /// - What: неизолированная async-функция — чтение (на акторе файла) и
    ///   разбор штампов идут вне главного потока.
    /// - Dependencies: `ChatConsoleFileSink.previousRunLines`, `entries`.
    package static func readPreviousRun(sessionID: String, sink: ChatConsoleFileSink,
                                        maxLines: Int, now: Date) async throws -> [GenerationLogEntry] {
        let tail = try await sink.previousRunLines(sessionID: sessionID, maxLines: maxLines)
        return entries(fromLines: tail.lines, now: now)
    }

    /// - Input: строки файла `штамп текст`, «сейчас», календарь.
    /// - Output: записи консоли с `fromPreviousRun = true`; пустые строки
    ///   пропускаются.
    /// - What: штамп без года — год берётся у «сейчас», а дата в будущем
    ///   (больше суток вперёд) относится к прошлому году; строка без штампа
    ///   получает время соседней строки и сохраняется целиком.
    /// - Dependencies: `GenerationLogLogic.stamp` (формат), DateFormatter.
    package static func entries(fromLines lines: [String], now: Date,
                                calendar: Calendar = .current) -> [GenerationLogEntry] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy dd.MM HH:mm:ss.SSS"
        let year = calendar.component(.year, from: now)
        let parsed: [(date: Date?, text: String)] = lines.compactMap { line in
            guard !line.isEmpty else { return nil }
            return parse(line, formatter: formatter, year: year, now: now)
        }
        let firstDate = parsed.lazy.compactMap { $0.date }.first ?? now
        var lastDate = firstDate
        return parsed.map { item in
            let date = item.date ?? lastDate
            lastDate = date
            return GenerationLogEntry(date: date, text: item.text, fromPreviousRun: true)
        }
    }

    /// - Input: строка файла, настроенный форматтер, год «сейчас», «сейчас».
    /// - Output: дата штампа (nil — штампа нет) и текст события.
    /// - What: разбор `dd.MM HH:mm:ss.SSS текст` с подбором года.
    /// - Dependencies: `stampLength`.
    private static func parse(_ line: String, formatter: DateFormatter,
                              year: Int, now: Date) -> (date: Date?, text: String) {
        let stamp = line.prefix(stampLength)
        let rest = line.dropFirst(stampLength)
        guard stamp.count == stampLength, rest.first == " " else { return (nil, line) }
        let text = String(rest.dropFirst())
        let tomorrow = now.addingTimeInterval(24 * 60 * 60)
        if let date = formatter.date(from: "\(year) \(stamp)"), date <= tomorrow {
            return (date, text)
        }
        if let date = formatter.date(from: "\(year - 1) \(stamp)") {
            return (date, text)
        }
        return (nil, line)
    }
}
