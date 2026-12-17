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
        let root = URL(fileURLWithPath: projectPath)
        return records(
            projectPath: projectPath,
            load: { ProjectFileIndexStore.load(projectPath: $0) },
            scan: { ProjectFileScanner.scan(root: $0) },
            save: { ProjectFileIndexStore.save(projectPath: $0, records: $1) },
            exists: { path in
                let full = path.hasPrefix("/") ? path : root.appendingPathComponent(path).path
                return FileManager.default.fileExists(atPath: full)
            }
        )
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
