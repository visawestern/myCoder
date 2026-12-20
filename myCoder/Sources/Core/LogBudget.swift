import Foundation

/// Общий бюджет на все журналы приложения (аудит 18.12, книга п. 5.2).
///
/// Кольцо `LogFile` ограничивает каждое семейство отдельно (10 МБ × 5), но
/// семейств много: api-server, smartsend, scroll, storage-audit, консоли
/// чатов, сырая диагностика стрима. Бюджет считает вместе все обычные файлы
/// под `root` — активные журналы и их архивы `.N` во всех подпапках — и
/// держит сумму не выше `maxTotalBytes`.
package struct LogBudget: Sendable, Equatable {
    /// Предел по умолчанию для всей папки `~/.mycoder/logs`: 50 МБ.
    package static let defaultTotalBytes: UInt64 = 50 * 1024 * 1024

    /// Папка, все файлы которой (рекурсивно) входят в бюджет.
    package let root: URL
    /// Предел суммы размеров всех файлов под `root`.
    package let maxTotalBytes: UInt64

    /// - Input: корень бюджета и предел в байтах (ноль поднимается до 1).
    /// - Output: бюджет.
    /// - What: хранит неизменяемую пару «папка — предел».
    /// - Dependencies: нет.
    package init(root: URL, maxTotalBytes: UInt64 = LogBudget.defaultTotalBytes) {
        self.root = root
        self.maxTotalBytes = max(maxTotalBytes, 1)
    }

    /// - Input: домашняя папка и предел.
    /// - Output: бюджет папки логов приложения `<home>/.mycoder/logs`.
    /// - What: тот же корень, который пишут все журналы приложения.
    /// - Dependencies: `MyCoderPaths.logsDir`.
    package static func appLogs(
        homeDirectory: URL, maxTotalBytes: UInt64 = LogBudget.defaultTotalBytes
    ) -> LogBudget {
        LogBudget(root: MyCoderPaths.logsDir(homeDirectory: homeDirectory), maxTotalBytes: maxTotalBytes)
    }

    /// Бюджет по умолчанию для файла журнала.
    ///
    /// - Input: файл журнала и предел.
    /// - Output: бюджет ближайшей папки `<home>/.mycoder/logs`, внутри которой
    ///   лежит файл (на любой глубине), или nil, если файл вне неё.
    /// - What: так все писатели — `AppLog`, `SmartSendLogFile`, scroll-лог,
    ///   `StorageAuditLog`, консоль чатов, диагностика `StreamDiagnostics` —
    ///   попадают в один бюджет без отдельной настройки каждого, а журналы во
    ///   временных папках тестов в него не попадают.
    /// - Dependencies: `MyCoderPaths.logsDir`.
    package static func enclosing(
        _ url: URL, maxTotalBytes: UInt64 = LogBudget.defaultTotalBytes
    ) -> LogBudget? {
        var directory = url.standardizedFileURL.deletingLastPathComponent()
        while directory.pathComponents.count > 2 {
            let home = directory.deletingLastPathComponent().deletingLastPathComponent()
            if MyCoderPaths.logsDir(homeDirectory: home).standardizedFileURL.path == directory.path {
                return LogBudget(root: directory, maxTotalBytes: maxTotalBytes)
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }

    /// Ключ корня в учёте процесса.
    package var key: String { LogBudget.pathKey(root) }

    /// Нижняя отметка: при превышении место освобождается до 90 % предела,
    /// чтобы следующие строки не запускали чистку на каждой записи.
    package var lowWaterBytes: UInt64 { maxTotalBytes - maxTotalBytes / 10 }

    /// - Input: URL файла или папки.
    /// - Output: канонический путь без `..` и симлинков.
    /// - What: один и тот же файл даёт одну строку, как бы ни был записан путь
    ///   (на macOS временные папки видны и через `/var`, и через `/private/var`).
    /// - Dependencies: Foundation.
    package static func pathKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// Один файл под корнем бюджета.
struct LogBudgetEntry {
    let url: URL
    let size: UInt64
    let modified: Date
    /// Номер архива `.N`; nil — активный журнал.
    let archiveIndex: Int?
}

extension LogFile {
    /// Проверка бюджета для приложения при запуске (сценарий «перезапуск»).
    ///
    /// - Input: домашняя папка.
    /// - Output: нет; ошибка не роняет запуск, а уходит строкой в общий лог.
    /// - What: до первых строк нового запуска приводит `~/.mycoder/logs` к
    ///   50 МБ, даже если прошлый запуск или старая версия оставили больше.
    /// - Dependencies: `enforceBudget`, `LogBudget.appLogs`, `AppLog.reportFailure`.
    package static func enforceAppBudgetAtLaunch(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        do {
            try enforceBudget(LogBudget.appLogs(homeDirectory: homeDirectory))
        } catch {
            // Замок `LogFile` здесь уже отпущен, поэтому писать в лог безопасно.
            AppLog.reportFailure("log budget check at launch", error: error)
        }
    }

    /// Резервирует место под строку в общем бюджете. Вызывается под замком.
    ///
    /// - Input: бюджет, размер будущей записи, файл, в который пишем
    ///   (его свежий хвост не удаляется), учёт сумм процесса, файловый менеджер.
    /// - Output: нет; бросает ошибку сканирования или удаления.
    /// - What: пока известная сумма плюс строка в пределе — только прибавляет
    ///   байты без обращения к диску. Если суммы ещё нет (первая запись после
    ///   запуска) или предел достигнут — пересчитывает папку и чистит её.
    /// - Dependencies: `shrinkToBudget`.
    static func reserveBudget(
        _ budget: LogBudget, bytes: UInt64, protecting url: URL,
        totals: inout [String: UInt64], manager: FileManager
    ) throws {
        let key = budget.key
        if let known = totals[key], known + bytes <= budget.maxTotalBytes {
            totals[key] = known + bytes
            return
        }
        let total = try shrinkToBudget(budget, reserving: bytes, protecting: url, manager: manager)
        totals[key] = total + bytes
    }

    /// Приводит папку бюджета к пределу. Вызывается под замком `LogFile`.
    ///
    /// - Input: бюджет, сколько байт сейчас будет дописано, защищённый файл
    ///   (тот, куда пишем; nil при запуске) и файловый менеджер.
    /// - Output: сумма размеров файлов после чистки.
    /// - What: если сумма вместе с будущей строкой больше предела, освобождает
    ///   место до нижней отметки: сначала удаляет архивы всех семейств от
    ///   старейшего к новейшему, затем целиком старейшие активные журналы, и
    ///   только в крайнем случае оставляет у защищённого файла свежий хвост.
    /// - Dependencies: `budgetEntries`, `removalOrder`, `trimToLineTail`.
    static func shrinkToBudget(
        _ budget: LogBudget, reserving incoming: UInt64, protecting protected: URL?,
        manager: FileManager
    ) throws -> UInt64 {
        let entries = try budgetEntries(under: budget.root, manager: manager)
        var total = entries.reduce(UInt64(0)) { $0 + $1.size }
        guard total + incoming > budget.maxTotalBytes else { return total }
        let target = budget.lowWaterBytes > incoming ? budget.lowWaterBytes - incoming : 0
        let protectedKey = protected.map(LogBudget.pathKey)
        for entry in removalOrder(entries, protectedKey: protectedKey) where total > target {
            try manager.removeItem(at: entry.url)
            total -= entry.size
        }
        guard total > target, let protectedKey,
              let current = entries.first(where: { LogBudget.pathKey($0.url) == protectedKey }) else {
            return total
        }
        let others = total - current.size
        let kept = try trimToLineTail(current.url, keeping: target > others ? target - others : 0)
        return others + kept
    }

    /// - Input: файлы папки и ключ защищённого файла.
    /// - Output: порядок удаления.
    /// - What: архивы от старейшего (по времени изменения; при равенстве —
    ///   больший номер `.N` старше), затем активные журналы от старейшего.
    ///   Защищённый файл не удаляется никогда: в нём самые свежие строки.
    /// - Dependencies: нет.
    static func removalOrder(_ entries: [LogBudgetEntry], protectedKey: String?) -> [LogBudgetEntry] {
        let candidates = entries.filter { entry in
            protectedKey.map { LogBudget.pathKey(entry.url) != $0 } ?? true
        }
        let archives = candidates.filter { $0.archiveIndex != nil }.sorted { left, right in
            if left.modified != right.modified { return left.modified < right.modified }
            return (left.archiveIndex ?? 0) > (right.archiveIndex ?? 0)
        }
        let active = candidates.filter { $0.archiveIndex == nil }.sorted { $0.modified < $1.modified }
        return archives + active
    }

    /// Все обычные файлы под папкой, включая подпапки (`chats`, `diagnostics`).
    ///
    /// - Input: папка и файловый менеджер.
    /// - Output: файлы с размером, временем изменения и номером архива;
    ///   пустой список, если папки нет.
    /// - What: рекурсивный обход; симлинки не проходятся (ни циклов, ни
    ///   чужих файлов в бюджете).
    /// - Dependencies: `FileManager.contentsOfDirectory`, `archiveIndex`.
    static func budgetEntries(under directory: URL, manager: FileManager) throws -> [LogBudgetEntry] {
        guard manager.fileExists(atPath: directory.path) else { return [] }
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey
        ]
        var entries: [LogBudgetEntry] = []
        for item in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) {
            let values = try item.resourceValues(forKeys: keys)
            if values.isDirectory == true {
                entries += try budgetEntries(under: item, manager: manager)
            } else if values.isRegularFile == true {
                entries.append(LogBudgetEntry(
                    url: item,
                    size: UInt64(max(values.fileSize ?? 0, 0)),
                    modified: values.contentModificationDate ?? .distantPast,
                    archiveIndex: archiveIndex(of: item)))
            }
        }
        return entries
    }

    /// - Input: файл.
    /// - Output: N для архива `имя.N`, иначе nil.
    /// - What: архив кольца — файл, чьё последнее расширение состоит из цифр.
    /// - Dependencies: нет.
    static func archiveIndex(of url: URL) -> Int? {
        let suffix = url.pathExtension
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(suffix)
    }

    /// - Input: protected log file and maximum retained bytes.
    /// - Output: bytes retained in the file after trimming.
    /// - What: retains a whole-record tail; a newest record that cannot fit
    ///   is skipped rather than retaining an invalid prefix or suffix.
    /// - Dependencies: FileHandle, wholeLineTail, precedingLineEnd.
    static func trimToLineTail(_ url: URL, keeping keep: UInt64) throws -> UInt64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { closeReadHandle(handle) }
        let size = try handle.seekToEnd()
        guard size > keep else { return size }
        var end = size
        var kept = Data()
        while keep > 0, end > 0 {
            if let tail = try wholeLineTail(handle, endingAt: end, keeping: keep) {
                kept = tail
                break
            }

            // The bounded read contained only part of the newest record.
            // Search before that window for the end of the previous record.
            end = try precedingLineEnd(handle, before: end - keep - 1)
        }
        try kept.write(to: url, options: .atomic)
        return UInt64(kept.count)
    }

    /// - Input: source handle, logical end and byte cap.
    /// - Output: whole-record tail, or nil when the last record cannot fit.
    /// - What: reads one byte before the cut to distinguish a full record boundary.
    /// - Dependencies: FileHandle, Data.
    private static func wholeLineTail(_ handle: FileHandle, endingAt end: UInt64,
                                      keeping keep: UInt64) throws -> Data? {
        guard end > keep else {
            try handle.seek(toOffset: 0)
            return try handle.read(upToCount: Int(end)) ?? Data()
        }
        try handle.seek(toOffset: end - keep - 1)
        let window = try handle.read(upToCount: Int(keep) + 1) ?? Data()
        let tail = window.dropFirst()
        if window.first == 0x0A { return Data(tail) }
        guard let boundary = tail.firstIndex(of: 0x0A) else { return nil }
        let following = tail.index(after: boundary)
        // A newline at the very end terminated the oversized record itself.
        guard following < tail.endIndex else { return nil }
        return Data(tail[following...])
    }

    /// - Input: source handle and the exclusive end of the remaining prefix.
    /// - Output: byte offset after its last newline, or zero if none exists.
    /// - What: skips an oversized record in 64 KiB reads without decoding fragments.
    /// - Dependencies: FileHandle, Data.
    private static func precedingLineEnd(_ handle: FileHandle, before offset: UInt64) throws -> UInt64 {
        var cursor = offset
        while cursor > 0 {
            let count = min(cursor, 64 * 1024)
            let start = cursor - count
            try handle.seek(toOffset: start)
            let block = try handle.read(upToCount: Int(count)) ?? Data()
            if let boundary = block.lastIndex(of: 0x0A) {
                return start + UInt64(block.distance(from: block.startIndex, to: boundary)) + 1
            }
            cursor = start
        }
        return 0
    }

    /// - Input: открытый на чтение файл.
    /// - Output: нет.
    /// - What: закрывает дескриптор. Ошибка закрытия файла, открытого только
    ///   на чтение, данных не теряет, а писать о ней в лог отсюда нельзя:
    ///   вызов идёт под замком `LogFile`, и запись в лог ждала бы саму себя.
    /// - Dependencies: `FileHandle.close`.
    static func closeReadHandle(_ handle: FileHandle) {
        do {
            try handle.close()
        } catch {
            // Намеренно пусто: см. описание выше.
        }
    }
}
