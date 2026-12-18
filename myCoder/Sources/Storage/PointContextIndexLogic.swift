import Foundation
import MyCoderCore

/// Guarantees the send path has a project index to compile from.
///
/// The index is otherwise built lazily, when the user opens the `@` picker or
/// searches project files. Point context must not silently do nothing until
/// then, so the first send with an empty index scans the project once and
/// persists the result.
package enum PointContextIndexLogic {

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
        let live = reconciled(stored, projectPath: projectPath)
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
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values.isRegularFile == true, let size = values.fileSize,
                      let mtime = values.contentModificationDate?.timeIntervalSince1970 else {
                    missing.append(record.path)
                    return nil
                }
                if size == record.size && mtime == record.lastModified { return record }
                guard size <= remaining,
                      ProjectFileIndexLogic.shouldIndex(relativePath: record.path, size: size) else { return nil }
                let data = try Data(contentsOf: url)
                remaining -= data.count
                let prefix = data.prefix(ProjectFileIndexLogic.defaultIndexSearchableTextMaxBytes)
                return FileIndexRecord(path: record.path, hash: ProjectFileScanner.hash(of: data),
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
