import Foundation
import Synchronization

/// Общий ограниченный файловый лог (аудит 5.2).
///
/// Текущий файл ограничен `maxBytes`; при ротации сохраняются четыре архива
/// (`.1` — новейший, `.4` — старейший). Вместе с текущим получается максимум
/// пять файлов по 10 МБ на одно семейство. Поверх колец семейств действует
/// общий `LogBudget` на всю папку логов (аудит 18.12): все журналы и их
/// архивы вместе не больше 50 МБ.
package enum LogFile {
    package static let maxBytes: UInt64 = 10 * 1024 * 1024
    package static let archiveCount = 4

    /// Что процесс помнит о файлах логов между записями.
    private struct State {
        /// URL-ы, чьи старые архивы уже подрезаны в этом процессе.
        var normalizedPaths: Set<String> = []
        /// Известная сумма байт под корнем бюджета (ключ — `LogBudget.key`).
        /// Нет ключа — этот процесс ещё не сканировал папку (первый запуск).
        var budgetTotals: [String: UInt64] = [:]
    }

    /// Сериализует ротацию, учёт бюджета и запись внутри процесса: два потока
    /// не должны одновременно перемещать `.1`, удалять чужой архив посреди
    /// записи или потерять строки на seek-to-end. `Mutex` (книга, п. 4.2)
    /// охраняет всё состояние и всю запись целиком.
    private static let state = Mutex(State())

    /// Дописывает строку; ошибки диска не роняют основную работу приложения.
    ///
    /// - Input: строка, URL, размер файла, число архивов и общий бюджет
    ///   (nil — бюджет папки логов приложения, в которой лежит файл).
    /// - Output: нет.
    /// - What: best-effort обёртка над `appendThrowing`.
    /// - Dependencies: `appendThrowing`.
    package static func append(
        _ line: String,
        to url: URL,
        maxBytes: UInt64 = LogFile.maxBytes,
        archiveCount: Int = LogFile.archiveCount,
        budget: LogBudget? = nil
    ) {
        try? appendThrowing(line, to: url, maxBytes: maxBytes, archiveCount: archiveCount, budget: budget)
    }

    /// Дописывает строку и сообщает ошибку вызывающему (для аудит-журналов).
    ///
    /// - Input: строка, URL, размер файла, число архивов, общий бюджет
    ///   (nil — `LogBudget.enclosing(url)`: папка логов приложения, если файл
    ///   в ней) и файловый менеджер.
    /// - Output: нет; бросает ошибку файловой операции.
    /// - What: поворачивает кольцо архивов до записи, ограничивает даже одну
    ///   слишком длинную строку, освобождает место в общем бюджете (сначала
    ///   старейшие архивы любых семейств) и дописывает строку в конец.
    /// - Dependencies: FileManager, FileHandle, `LogBudget`, `reserveBudget`.
    package static func appendThrowing(
        _ line: String,
        to url: URL,
        maxBytes: UInt64 = LogFile.maxBytes,
        archiveCount: Int = LogFile.archiveCount,
        budget: LogBudget? = nil,
        fileManager: FileManager = .default
    ) throws {
        let sharedBudget = budget ?? LogBudget.enclosing(url)
        try state.withLock { state in
            let manager = fileManager
            try manager.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Одна строка не может быть больше ни файла, ни всего бюджета.
            let lineLimit = min(maxBytes, sharedBudget?.maxTotalBytes ?? maxBytes)
            let data = boundedData(SecretRedactor.redact(line), maxBytes: lineLimit)
            let currentSize = fileSize(url, manager: manager)
            if !state.normalizedPaths.contains(url.path) {
                // Первый запуск после обновления: старые архивы могли вырасти без
                // ротации — подрезаем их сразу, не дожидаясь нового витка кольца.
                try trimArchives(url, archiveCount: archiveCount, maxBytes: maxBytes, manager: manager)
                state.normalizedPaths.insert(url.path)
            }
            if currentSize > 0, currentSize + UInt64(data.count) > maxBytes {
                try rotate(url, archiveCount: archiveCount, maxBytes: maxBytes, manager: manager)
            }
            if let sharedBudget {
                try reserveBudget(sharedBudget, bytes: UInt64(data.count), protecting: url,
                                  totals: &state.budgetTotals, manager: manager)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                handle.seekToEndOfFile()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url)
            }
        }
    }

    /// Проверка бюджета без записи: старт приложения и тесты «перезапуска».
    ///
    /// - Input: бюджет и файловый менеджер.
    /// - Output: нет; бросает ошибку сканирования или удаления.
    /// - What: под общим замком пересчитывает размер папки логов по диску,
    ///   при превышении удаляет старейшие архивы (затем старейшие файлы) и
    ///   запоминает новую сумму для следующих записей этого процесса.
    /// - Dependencies: `shrinkToBudget`, `state`.
    package static func enforceBudget(_ budget: LogBudget, fileManager: FileManager = .default) throws {
        try state.withLock { state in
            let total = try shrinkToBudget(budget, reserving: 0, protecting: nil, manager: fileManager)
            state.budgetTotals[budget.key] = total
        }
    }

    /// Забывает всё, что процесс знал о файлах под корнем бюджета.
    ///
    /// - Input: бюджет, чья папка «перезапускается».
    /// - Output: нет.
    /// - What: убирает накопленную сумму и отметки подрезанных архивов, как
    ///   будто приложение запустилось заново: следующая запись пересчитает
    ///   папку по диску. Шов для тестов перезапуска на временной папке.
    /// - Dependencies: `state`.
    package static func forgetProcessState(for budget: LogBudget) {
        let prefix = budget.key.hasSuffix("/") ? budget.key : budget.key + "/"
        state.withLock { state in
            state.budgetTotals[budget.key] = nil
            state.normalizedPaths = state.normalizedPaths.filter { path in
                !LogBudget.pathKey(URL(fileURLWithPath: path)).hasPrefix(prefix)
            }
        }
    }

    /// Сдвигает `.N → .N+1`, удаляет самый старый архив и текущий делает `.1`.
    /// - Input: файл лога, число архивов, лимит байт, файловый менеджер.
    /// - Output: нет; ошибки записи пробрасываются.
    /// - What: ротация по размеру с сохранением порядка строк в архивах.
    /// - Dependencies: `trimArchives`, `trimIfNeeded`.
    private static func rotate(
        _ url: URL, archiveCount: Int, maxBytes: UInt64, manager: FileManager
    ) throws {
        guard archiveCount > 0 else {
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            return
        }
        try trimArchives(url, archiveCount: archiveCount, maxBytes: maxBytes, manager: manager)
        try trimIfNeeded(url, maxBytes: maxBytes, manager: manager)
        let oldest = url.appendingPathExtension("\(archiveCount)")
        if manager.fileExists(atPath: oldest.path) { try manager.removeItem(at: oldest) }
        if archiveCount > 1 {
            for index in stride(from: archiveCount - 1, through: 1, by: -1) {
                let source = url.appendingPathExtension("\(index)")
                let destination = url.appendingPathExtension("\(index + 1)")
                guard manager.fileExists(atPath: source.path) else { continue }
                if manager.fileExists(atPath: destination.path) {
                    try manager.removeItem(at: destination)
                }
                try manager.moveItem(at: source, to: destination)
            }
        }
        try manager.moveItem(at: url, to: url.appendingPathExtension("1"))
    }

    /// - Input: файл лога, число архивов, лимит байт, файловый менеджер.
    /// - Output: нет; лишние и слишком большие архивы удаляются/урезаются.
    /// - What: держит суммарный размер логов в пределах `archiveCount × maxBytes`.
    /// - Dependencies: `trimIfNeeded`.
    private static func trimArchives(
        _ url: URL, archiveCount: Int, maxBytes: UInt64, manager: FileManager
    ) throws {
        guard archiveCount > 0 else { return }
        for index in 1...archiveCount {
            try trimIfNeeded(url.appendingPathExtension("\(index)"), maxBytes: maxBytes, manager: manager)
        }
    }

    /// Старый лог без ротации (например, 175 МБ до обновления) сохраняет
    /// только последние `maxBytes` байт, чтобы архив сразу вписался в лимит.
    /// - Input: файл, лимит байт, файловый менеджер.
    /// - Output: нет; файл урезан до хвоста, если был больше лимита.
    /// - Dependencies: `fileSize`.
    private static func trimIfNeeded(_ url: URL, maxBytes: UInt64, manager: FileManager) throws {
        let size = fileSize(url, manager: manager)
        guard size > maxBytes else { return }
        let keep = Int(min(maxBytes, UInt64(Int.max)))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: size - UInt64(keep))
        let tail = try handle.read(upToCount: keep) ?? Data()
        try tail.write(to: url, options: .atomic)
    }

    /// - Input: файл и файловый менеджер.
    /// - Output: размер в байтах (0, если файла нет).
    /// - What: безопасное чтение атрибутов без исключений.
    /// - Dependencies: `FileManager`.
    private static func fileSize(_ url: URL, manager: FileManager) -> UInt64 {
        ((try? manager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// Ограничивает строку по UTF-8 байтам, не разрывая Character.
    /// - Input: строка и лимит байт.
    /// - Output: данные не длиннее лимита.
    /// - What: обрезает по границе Character, чтобы не ломать UTF-8.
    /// - Dependencies: нет.
    private static func boundedData(_ line: String, maxBytes: UInt64) -> Data {
        let limit = Int(min(maxBytes, UInt64(Int.max)))
        let original = Data(line.utf8)
        guard original.count > limit else { return original }
        let marker = "…"
        var prefix = ""
        for character in line {
            let candidate = prefix + String(character)
            if candidate.utf8.count + marker.utf8.count > limit { break }
            prefix = candidate
        }
        let bounded = prefix + marker
        return Data(bounded.utf8)
    }
}
