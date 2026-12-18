import Foundation

package struct ProjectFileIndexSnapshot: Codable, Equatable {
    package let projectPath: String
    package let records: [FileIndexRecord]

    package init(projectPath: String, records: [FileIndexRecord]) {
        self.projectPath = projectPath
        self.records = records
    }
}

package enum ProjectFileIndexPersistenceLogic {
    /// - Input: путь проекта и записи.
    /// - Output: JSON-данные снимка или nil.
    /// - What: оборачивает записи в `ProjectFileIndexSnapshot` и кодирует.
    /// - Dependencies: `ProjectFileIndexSnapshot`, `JSONEncoder`.
    package static func encode(projectPath: String, records: [FileIndexRecord]) -> Data? {
        let snapshot = ProjectFileIndexSnapshot(projectPath: projectPath, records: records)
        return try? JSONEncoder().encode(snapshot)
    }

    /// - Input: JSON-данные.
    /// - Output: снимок индекса или nil.
    /// - What: декодирует `ProjectFileIndexSnapshot`.
    /// - Dependencies: `JSONDecoder`.
    package static func decode(data: Data) -> ProjectFileIndexSnapshot? {
        try? JSONDecoder().decode(ProjectFileIndexSnapshot.self, from: data)
    }

    /// - Input: текущие и отсканированные записи.
    /// - Output: записи после применения дельты.
    /// - What: upsert-ит новые и удаляет отсутствующие по путям.
    /// - Dependencies: `ProjectFileIndexLogic.recordsByPath`.
    package static func applyDelta(
        current: [FileIndexRecord],
        scanned: [FileIndexRecord]
    ) -> [FileIndexRecord] {
        var byPath = ProjectFileIndexLogic.recordsByPath(current)
        let scannedByPath = ProjectFileIndexLogic.recordsByPath(scanned)
        for path in scannedByPath.keys.sorted() {
            guard let record = scannedByPath[path] else { continue }
            if let existing = byPath[path],
               existing.hash == record.hash,
               existing.lastModified == record.lastModified {
                continue
            }
            byPath[path] = record
        }
        for path in byPath.keys where scannedByPath[path] == nil {
            byPath.removeValue(forKey: path)
        }
        return byPath.values.sorted { $0.path < $1.path }
    }
}

package enum IndexingSettingsLogic {
    /// Automatic indexing is event-driven: FSEvents update the project index
    /// for changed files/directories without rescanning the whole project.
    /// A one-time bounded baseline is built in the background when a workspace
    /// opens (see PointContextIndexLogic).
    package static let automaticIndexingIsAvailable = true
    package static let statusMessage = "Automatic indexing tracks file changes via FSEvents."
}
