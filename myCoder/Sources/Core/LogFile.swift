import Foundation
import Synchronization

/// Общий ограниченный файловый лог (аудит 5.2).
///
/// Текущий файл ограничен `maxBytes`; при ротации сохраняются четыре архива
/// (`.1` — новейший, `.4` — старейший). Вместе с текущим получается максимум
/// пять файлов по 10 МБ, то есть не больше 50 МБ на один лог.
package enum LogFile {
    package static let maxBytes: UInt64 = 10 * 1024 * 1024
    package static let archiveCount = 4

    /// Сериализует ротацию и запись внутри процесса: два потока не должны
    /// одновременно перемещать `.1` или потерять строки на seek-to-end.
    /// URL-ы, чьи старые архивы уже подрезаны в этом процессе. `Mutex`
    /// (книга, п. 4.2) охраняет и это множество, и всю запись целиком.
    private static let normalizedPaths = Mutex(Set<String>())

    /// Дописывает строку; ошибки диска не роняют основную работу приложения.
    ///
    /// - Input: строка, URL, размер файла и число архивов.
    /// - Output: нет.
    /// - What: best-effort обёртка над `appendThrowing`.
    /// - Dependencies: `appendThrowing`.
    package static func append(
        _ line: String,
        to url: URL,
        maxBytes: UInt64 = LogFile.maxBytes,
        archiveCount: Int = LogFile.archiveCount
    ) {
        try? appendThrowing(line, to: url, maxBytes: maxBytes, archiveCount: archiveCount)
    }

    /// Дописывает строку и сообщает ошибку вызывающему (для аудит-журналов).
    ///
    /// - Input: строка, URL, размер файла и число архивов.
    /// - Output: нет; бросает ошибку файловой операции.
    /// - What: поворачивает кольцо архивов до записи, ограничивает даже одну
    ///   слишком длинную строку и дописывает её в конец.
    /// - Dependencies: FileManager, FileHandle.
    package static func appendThrowing(
        _ line: String,
        to url: URL,
        maxBytes: UInt64 = LogFile.maxBytes,
        archiveCount: Int = LogFile.archiveCount,
        fileManager: FileManager = .default
    ) throws {
        try normalizedPaths.withLock { normalizedPaths in
            let manager = fileManager
            try manager.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = boundedData(SecretRedactor.redact(line), maxBytes: maxBytes)
            let currentSize = fileSize(url, manager: manager)
            if !normalizedPaths.contains(url.path) {
                // Первый запуск после обновления: старые архивы могли вырасти без
                // ротации — подрезаем их сразу, не дожидаясь нового витка кольца.
                try trimArchives(url, archiveCount: archiveCount, maxBytes: maxBytes, manager: manager)
                normalizedPaths.insert(url.path)
            }
            if currentSize > 0, currentSize + UInt64(data.count) > maxBytes {
                try rotate(url, archiveCount: archiveCount, maxBytes: maxBytes, manager: manager)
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
