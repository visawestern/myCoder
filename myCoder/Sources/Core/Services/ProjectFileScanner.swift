import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Real recursive file scanner producing FileIndexRecords for a project
/// (plan Раздел 7 Блок 3). Pure Foundation + CryptoKit — fully testable on a
/// temp directory (no FSEvents needed for the scan itself). The FSEvents
/// subscription that triggers re-scans is a thin app-layer wrapper around this.
package enum ProjectFileScanner {
    /// Scan `root` recursively and return index records for indexable files.
    /// Honors ProjectFileIndexLogic excludes/size caps and optional gitignore
    /// patterns. Skips unreadable files rather than throwing.
    /// - Input: `root` — String, `gitignorePatterns` — [String], `maxFileSize` — Int, `maxRecords` — Int, `maxReadBytes` — Int, `fileManager` — FileManager
    /// - Output: [FileIndexRecord]
    /// - What: Scan `root` recursively and return index records for indexable files. Honors ProjectFileIndexLogic excludes/size caps and optional gitignore patterns. Skips unreadable files rather than throwing.
    /// - Dependencies: `ProjectFileIndexLogic.defaultMaxFileSize`, `ProjectFileIndexLogic.defaultMaxIndexRecords`, `ProjectFileIndexLogic.defaultMaxScanBytes`, `FileManager`, `FileIndexRecord`, `ProjectFileIndexLogic.shouldExclude`
    package static func scan(root: String,
                    gitignorePatterns: [String] = [],
                    maxFileSize: Int = ProjectFileIndexLogic.defaultMaxFileSize,
                    maxRecords: Int = ProjectFileIndexLogic.defaultMaxIndexRecords,
                    maxReadBytes: Int = ProjectFileIndexLogic.defaultMaxScanBytes,
                    fileManager: FileManager = .default) -> [FileIndexRecord] {
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else { return [] }

        var records: [FileIndexRecord] = []
        var readBytes = 0
        for case let fileURL as URL in enumerator {
            guard records.count < maxRecords else { break }
            let rel = relativePath(of: fileURL, from: rootURL)
            // Prune excluded directories early so we don't descend into them.
            if ProjectFileIndexLogic.shouldExclude(relativePath: rel, gitignorePatterns: gitignorePatterns) {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            let size = values?.fileSize ?? 0
            guard ProjectFileIndexLogic.shouldIndex(relativePath: rel, size: size,
                                                    gitignorePatterns: gitignorePatterns,
                                                    maxFileSize: maxFileSize) else { continue }
            guard let data = try? Data(contentsOf: fileURL) else { continue }
            readBytes += data.count
            guard readBytes <= maxReadBytes else { break }
            let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let ext = (rel as NSString).pathExtension
            let searchableText: String? = {
                let prefix = Data(data.prefix(ProjectFileIndexLogic.defaultIndexSearchableTextMaxBytes))
                guard !prefix.contains(0) else { return nil }
                // Truncation can split a multi-byte UTF-8 character at the
                // cap. A strict decode returns nil and silently drops ALL
                // searchable text for the file; replacement decoding keeps
                // the readable prefix.
                return String(decoding: prefix, as: UTF8.self)
            }()
            records.append(FileIndexRecord(
                path: rel,
                hash: hash(of: data),
                size: size,
                lastModified: mtime,
                language: ProjectFileIndexLogic.language(forExtension: ext),
                searchableText: searchableText
            ))
        }
        return records.sorted { $0.path < $1.path }
    }

    /// Content hash for incremental change detection. SHA-256 on Apple
    /// platforms; a deterministic FNV-1a fallback where CryptoKit is absent
    /// (Linux CI) — both are stable per content, which is all the delta needs.
    /// - Input: `data` — Data
    /// - Output: String
    /// - What: Content hash for incremental change detection. SHA-256 on Apple platforms; a deterministic FNV-1a fallback where CryptoKit is absent (Linux CI) — both are stable per content, which is all the delta needs.
    /// - Dependencies: `CryptoKit`, `SHA256.hash`, `UInt64`
    package static func hash(of data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        var h: UInt64 = 0xcbf29ce484222325
        for byte in data {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return String(format: "%016x", h)
        #endif
    }

    /// - Input: `url`; `root` — корень.
    /// - Output: путь относительно корня или имя файла, если вне корня.
    /// - What: нормализует пути и срезает префикс корня.
    /// - Dependencies: Foundation (`standardizedFileURL`).
    package static func relativePath(of url: URL, from root: URL) -> String {
        let full = url.standardizedFileURL.path
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return full.hasPrefix(base) ? String(full.dropFirst(base.count)) : url.lastPathComponent
    }

    /// Full incremental index update: scan, diff against current records,
    /// return the delta to apply to the project index DB.
    /// - Input: `root` — String, `current` — [FileIndexRecord], `gitignorePatterns` — [String]
    /// - Output: ProjectFileIndexLogic.IndexDelta
    /// - What: Full incremental index update: scan, diff against current records, return the delta to apply to the project index DB.
    /// - Dependencies: `FileIndexRecord`, `ProjectFileIndexLogic`, `IndexDelta`, `ProjectFileIndexLogic.computeDelta`
    package static func incrementalUpdate(root: String,
                                 current: [FileIndexRecord],
                                 gitignorePatterns: [String] = []) -> ProjectFileIndexLogic.IndexDelta {
        let scanned = scan(root: root, gitignorePatterns: gitignorePatterns)
        return ProjectFileIndexLogic.computeDelta(current: current, scanned: scanned)
    }
}
