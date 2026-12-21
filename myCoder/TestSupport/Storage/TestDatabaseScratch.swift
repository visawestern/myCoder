import Foundation
import MyCoderStorage
import Synchronization

/// Test-only scratch space. Keeps every temporary project database out of the
/// real `~/.mycoder/mycoder.db` (which is 1 GB+ and makes schema creation take
/// tens of minutes) and out of `/var/folders/.../T` (test garbage requirement:
/// everything under `/tmp`).
///
/// Production code is untouched: `ProjectDatabaseManager` already exposes
/// `manager(forProjectPath:homeDirectory:)` for exactly this purpose.
package enum TestDatabaseScratch {
    /// Под $TMPDIR: у каждого процесса scripts/test-parallel.sh свой TMPDIR.
    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mycoder-tests", isDirectory: true)

    /// A fresh isolated directory under $TMPDIR for one test.
    package static func directory(_ prefix: String) throws -> URL {
        let dir = root.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Stable scratch home per project path. `evictProject` + reopen must see
    /// the same database file. Cache one unique directory per normalized path
    /// so distinct projects never share a home because of a hash collision.
    private static let homesByPath = Mutex<[String: URL]>([:])

    package static func home(forProjectPath path: String) -> URL {
        let normalized = (path as NSString).standardizingPath
        return homesByPath.withLock { homes in
            if let existing = homes[normalized] { return existing }
            let home = root.appendingPathComponent("db-home-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            homes[normalized] = home
            return home
        }
    }

    /// A project database manager backed by an isolated scratch home, NOT the
    /// user's real database. Drop-in replacement for
    /// `ProjectDatabaseManager.manager(forProjectPath:)` in tests.
    package static func manager(forProjectPath path: String) throws -> ProjectDatabaseManager {
        try manager(forProjectPath: path, home: home(forProjectPath: path))
    }

    /// Same scratch home across reopen calls — use when a test must see data
    /// persisted by an earlier manager instance.
    package static func manager(forProjectPath path: String, home: URL) throws -> ProjectDatabaseManager {
        try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: home)
    }

    /// Remove a scratch directory and evict its pooled connection.
    package static func cleanup(_ dir: URL) {
        ProjectDatabaseManager.evictProject(projectPath: dir.path)
        try? FileManager.default.removeItem(at: dir)
    }
}
