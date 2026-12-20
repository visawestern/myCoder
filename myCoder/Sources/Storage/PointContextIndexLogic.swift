import Foundation
import MyCoderCore
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Guarantees the send path has a project index to compile from.
///
/// The index is otherwise built lazily, when the user opens the `@` picker or
/// searches project files. Point context must not silently do nothing until
/// then, so the first send with an empty index scans the project once and
/// persists the result.
package enum PointContextIndexLogic {
    /// Размер и mtime могут совпасть после замены каталога или восстановления
    /// архива. Доверяем только хешу, сверённому в этом процессе для этой
    /// версии файла. ctime меняется и при записи на месте с возвратом mtime.
    private struct VerifiedVersion: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int
        let hash: String

        init(_ info: stat, hash: String) {
            device = info.st_dev
            inode = info.st_ino
            #if canImport(Darwin)
            let changed = info.st_ctimespec
            #else
            let changed = info.st_ctim
            #endif
            seconds = changed.tv_sec
            nanoseconds = changed.tv_nsec
            self.hash = hash
        }
    }

    private static let verified = Mutex<[String: VerifiedVersion]>([:])

    /// - Input: путь проекта.
    /// - Output: живые записи индекса, сверенные с диском.
    /// - What: читает сохранённый индекс, выкидывает записи об удалённых мимо
    ///   приложения файлах и сохраняет почищенный; пустой индекс сканирует.
    /// - Dependencies: `records(projectPath:load:scan:save:exists:)`.
    package static func records(projectPath: String) -> [FileIndexRecord] {
        guard !projectPath.isEmpty else { return [] }
        let root = URL(fileURLWithPath: projectPath)
        let stored = ProjectFileIndexStore.load(projectPath: projectPath)
        guard !stored.isEmpty else {
            return records(projectPath: projectPath, load: { _ in [] }, exists: nil)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return [] }
        var live = reconciled(stored, projectPath: projectPath)
        if live.count < stored.count {
            // Переименование при закрытом приложении не порождает FSEvents
            // для новой сессии. Найдём новые имена уже для первого запроса.
            let scanned = ProjectFileScanner.scan(root: projectPath)
            live = ProjectFileIndexPersistenceLogic.applyDelta(current: live, scanned: scanned)
        }
        if live != stored {
            ProjectFileIndexStore.save(projectPath: projectPath, records: live)
        }
        return live
    }

    /// - Input: снимок файлов и корень проекта.
    /// - Output: записи обычных файлов с актуальными размерами и текстом.
    /// - What: перечитывает только изменённые файлы, удаляет из графа
    ///   исчезнувшие пути даже при опустевшем файловом индексе.
    /// - Dependencies: ProjectFileScanner, CodeIndexStore, AppLog.
    package static func reconciled(_ stored: [FileIndexRecord], projectPath: String) -> [FileIndexRecord] {
        guard !projectPath.isEmpty else { return [] }
        let root = URL(fileURLWithPath: projectPath).standardizedFileURL
        var missing: [String] = []
        var remaining = ProjectFileIndexLogic.defaultMaxScanBytes
        let live = stored.compactMap { record -> FileIndexRecord? in
            let url = record.path.hasPrefix("/") ? URL(fileURLWithPath: record.path) : root.appendingPathComponent(record.path)
            guard url.standardizedFileURL.path.hasPrefix(root.path + "/") else { return nil }
            do {
                var info = stat()
                guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                    missing.append(record.path)
                    return nil
                }
                let size = Int(info.st_size)
                let version = VerifiedVersion(info, hash: record.hash)
                if size == record.size, verified.withLock({ $0[url.path] }) == version { return record }
                guard size <= remaining,
                      ProjectFileIndexLogic.shouldIndex(relativePath: record.path, size: size) else { return nil }
                guard let mtime = try url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate?.timeIntervalSince1970 else { return nil }
                let data = try Data(contentsOf: url)
                remaining -= data.count
                let hash = ProjectFileScanner.hash(of: data)
                verified.withLock { cache in
                    if cache.count >= ProjectFileIndexLogic.defaultMaxIndexRecords, cache[url.path] == nil {
                        cache.removeAll(keepingCapacity: true)
                    }
                    cache[url.path] = VerifiedVersion(info, hash: hash)
                }
                if hash == record.hash, size == record.size, mtime == record.lastModified { return record }
                let prefix = data.prefix(ProjectFileIndexLogic.defaultIndexSearchableTextMaxBytes)
                return FileIndexRecord(path: record.path, hash: hash,
                                       size: data.count, lastModified: mtime, language: record.language,
                                       searchableText: prefix.contains(0) ? nil : String(decoding: prefix, as: UTF8.self))
            } catch {
                if !FileManager.default.fileExists(atPath: url.path) { missing.append(record.path) }
                return nil
            }
        }
        removeFromGraph(missing, projectPath: projectPath)
        return live
    }

    /// - Input: удалённые пути и проект.
    /// - Output: нет.
    /// - What: синхронизирует граф при удалении через FSEvents и при старте.
    /// - Dependencies: CodeIndexStore, AppLog.
    package static func removeFromGraph(_ paths: [String], projectPath: String) {
        guard !paths.isEmpty else { return }
        AppLog.attempt("Remove deleted files from code index") {
            try CodeIndexStore.open(projectPath: projectPath).remove(paths: paths)
        }
    }

    /// - Input: путь проекта; инъецируемые чтение/скан/сохранение и проверка
    ///   существования файла (nil — без сверки с диском, так в чистых тестах).
    /// - Output: записи индекса.
    /// - What: пустой индекс сканируется один раз; непустой сверяется с диском
    ///   (книга, п. 1.6) и чистится от записей об удалённых файлах.
    /// - Dependencies: `ProjectFileIndexPersistenceLogic`.
    package static func records(projectPath: String,
                        load: (String) -> [FileIndexRecord] = { ProjectFileIndexStore.load(projectPath: $0) },
                        scan: (String) -> [FileIndexRecord] = { ProjectFileScanner.scan(root: $0) },
                        save: (String, [FileIndexRecord]) -> Void = {
                            ProjectFileIndexStore.save(projectPath: $0, records: $1)
                        },
                        exists: ((String) -> Bool)? = nil) -> [FileIndexRecord] {
        guard !projectPath.isEmpty else { return [] }
        let stored = load(projectPath)
        guard !stored.isEmpty else {
            let scanned = scan(projectPath)
            guard !scanned.isEmpty else { return [] }
            let records = ProjectFileIndexPersistenceLogic.applyDelta(current: [], scanned: scanned)
            save(projectPath, records)
            return records
        }
        guard let exists else { return stored }
        // Сверка с диском: запись об удалённом файле не возвращается в контекст
        // и вычищается из сохранённого индекса.
        let alive = stored.filter { exists($0.path) }
        if alive.count != stored.count { save(projectPath, alive) }
        return alive
    }
}
