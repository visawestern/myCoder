import Foundation
import MyCoderCore
import MyCoderStorage
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Test-only physical storage owner. The runner must supply MYCODER_TEST_TMP;
/// Foundation's ambient temp and the current user's home are never fallbacks.
package enum TestDatabaseScratch {
    private enum Failure: Error, Sendable {
        case invalidRunnerRoot, ownershipChanged, invalidPrefix, allocationFailed
    }

    private struct OwnedDirectory: Sendable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        let owner: uid_t
    }

    private struct ProcessScope: Sendable {
        let base: OwnedDirectory
        let root: OwnedDirectory
    }

    private static let scope: Result<ProcessScope, Failure> = {
        do {
            guard TestRunDetector.isRunningTests else { throw Failure.invalidRunnerRoot }
            let base = try explicitRunnerDirectory()
            let directory = try allocate(in: base, prefix: "mycoder-storage-fixtures")
            return .success(ProcessScope(base: base, root: directory))
        } catch let error as Failure {
            return .failure(error)
        } catch {
            return .failure(.allocationFailed)
        }
    }()

    // Every helper-allocated directory is tracked by its immutable POSIX
    // identity; cleanup cannot act on an arbitrary caller-supplied path.
    private static let ownedChildren = Mutex<[String: OwnedDirectory]>([:])
    // Same home for normalized aliases, including concurrent/reopen calls.
    private static let homesByPath = Mutex<[String: OwnedDirectory]>([:])

    /// - Input: explicit, private process runner scratch.
    /// - Output: the same process-owned, exclusive subdirectory on every access.
    /// - What: direct test fixtures can retain their existing child names without sharing an ambient directory.
    /// - Dependencies: checkedScope, POSIX ownership.
    package static var runnerRoot: URL {
        do { return try checkedScope().root.url }
        catch { preconditionFailure("Storage test requires an existing owner-only MYCODER_TEST_TMP") }
    }

    /// - Input: a synthetic test-generated name, never a path.
    /// - Output: one previously nonexistent private directory.
    /// - What: allocate exclusively below the verified process root and record identity.
    /// - Dependencies: mkdtemp, ownedChildren.
    package static func directory(_ prefix: String) throws -> URL {
        let scope = try checkedScope()
        let child = try allocate(in: scope.root, prefix: prefix)
        ownedChildren.withLock { $0[child.url.path] = child }
        return child.url
    }

    /// - Input: synthetic project path (used only as a normalized lookup key).
    /// - Output: stable independent database home for that exact normalized path.
    /// - What: concurrent lookups atomically create only one owned home, and a changed directory fails closed.
    /// - Dependencies: homesByPath, directory.
    package static func home(forProjectPath path: String) -> URL {
        let normalized = (path as NSString).standardizingPath
        return homesByPath.withLock { homes in
            do {
                _ = try checkedScope()
                if let existing = homes[normalized] {
                    try requireIdentity(existing)
                    return existing.url
                }
                let child = try allocate(in: checkedScope().root, prefix: "db-home")
                ownedChildren.withLock { $0[child.url.path] = child }
                homes[normalized] = child
                return child.url
            } catch {
                preconditionFailure("Unable to allocate an exact private storage fixture home")
            }
        }
    }

    package static func manager(forProjectPath path: String) throws -> ProjectDatabaseManager {
        try manager(forProjectPath: path, home: home(forProjectPath: path))
    }

    package static func manager(forProjectPath path: String, home: URL) throws -> ProjectDatabaseManager {
        try ProjectDatabaseManager.manager(forProjectPath: path, homeDirectory: home)
    }

    /// - Input: one original URL from directory() or home(forProjectPath:).
    /// - Output: removes only that captured unchanged child, never an unknown directory.
    /// - What: preserve the existing nonthrowing cleanup API, but never hide an ownership refusal.
    /// - Dependencies: cleanupOwned.
    package static func cleanup(_ dir: URL) {
        do { _ = try cleanupOwned(dir) }
        catch { preconditionFailure("Storage fixture directory was replaced or could not be safely removed") }
    }

    /// - Input: claimed exact helper-owned child (not a nested path or a foreign root).
    /// - Output: true only if that exact unchanged child's cleanup completed.
    /// - What: serialize cleanup with home lookup; reject replacement before filesystem removal.
    /// - Dependencies: ownedChildren, homesByPath, requireIdentity.
    package static func cleanupOwned(_ dir: URL) throws -> Bool {
        try homesByPath.withLock { homes in
            let removed = try ownedChildren.withLock { children -> Bool in
                guard let owned = children[dir.path] else { return false }
                _ = try checkedScope()
                try requireIdentity(owned)
                ProjectDatabaseManager.evictProject(projectPath: dir.path)
                try FileManager.default.removeItem(at: owned.url)
                children.removeValue(forKey: dir.path)
                return true
            }
            if removed { homes = homes.filter { $0.value.url.path != dir.path } }
            return removed
        }
    }

    private static func explicitRunnerDirectory() throws -> OwnedDirectory {
        guard let raw = ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"],
              raw.hasPrefix("/"), !raw.utf8.contains(0) else { throw Failure.invalidRunnerRoot }
        let parts = raw.split(separator: "/")
        guard !parts.isEmpty, !parts.contains("."), !parts.contains("..") else {
            throw Failure.invalidRunnerRoot
        }
        let input = "/" + parts.joined(separator: "/")
        #if os(macOS)
        let spelling = input.hasPrefix("/tmp/") || input.hasPrefix("/var/folders/") ? "/private" + input : input
        guard getuid() != 0, spelling.hasPrefix("/private/tmp/") || spelling.hasPrefix("/private/var/folders/") else {
            throw Failure.invalidRunnerRoot
        }
        #else
        let spelling = input
        guard spelling.hasPrefix("/tmp/") || spelling.hasPrefix("/var/tmp/") else {
            throw Failure.invalidRunnerRoot
        }
        #endif
        guard getuid() == geteuid() else { throw Failure.invalidRunnerRoot }
        return try inspect(URL(fileURLWithPath: spelling, isDirectory: true))
    }

    private static func checkedScope() throws -> ProcessScope {
        let scope = try Self.scope.get()
        try requireIdentity(scope.base)
        try requireIdentity(scope.root)
        return scope
    }

    private static func allocate(in parent: OwnedDirectory, prefix: String) throws -> OwnedDirectory {
        try requireIdentity(parent)
        guard !prefix.isEmpty, !prefix.utf8.contains(0), !prefix.contains("/"),
              prefix != ".", prefix != ".." else { throw Failure.invalidPrefix }
        var template = Array(parent.url.appendingPathComponent(prefix + "-XXXXXX").path.utf8CString)
        let path = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let pointer = buffer.baseAddress, let allocated = mkdtemp(pointer) else { return nil }
            return String(cString: allocated)
        }
        guard let path else { throw Failure.allocationFailed }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard root.deletingLastPathComponent().path == parent.url.path else { throw Failure.ownershipChanged }
        try requireIdentity(parent)
        return try inspect(root)
    }

    private static func inspect(_ url: URL) throws -> OwnedDirectory {
        guard let resolved = url.path.withCString({ realpath($0, nil) }) else { throw Failure.invalidRunnerRoot }
        defer { free(resolved) }
        guard String(cString: resolved) == url.path else { throw Failure.ownershipChanged }
        var value = stat()
        guard url.path.withCString({ lstat($0, &value) }) == 0,
              value.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              value.st_mode & mode_t(0o7777) == mode_t(0o700),
              value.st_uid == geteuid() else { throw Failure.invalidRunnerRoot }
        return OwnedDirectory(url: url, device: value.st_dev, inode: value.st_ino, owner: value.st_uid)
    }

    private static func requireIdentity(_ owned: OwnedDirectory) throws {
        let current = try inspect(owned.url)
        guard current.device == owned.device, current.inode == owned.inode, current.owner == owned.owner else {
            throw Failure.ownershipChanged
        }
    }
}
