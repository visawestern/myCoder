import Foundation
import Synchronization
import MyCoderCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The admitted graph reader must not resolve a file through an unowned
/// parent symlink. Open one descriptor-relative component at a time, and
/// read the final regular file through that same descriptor. Never reopen
/// an already-checked path by name.
package enum OwnedPointGraphFiles {
    private struct Version: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int
        let size: Int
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
            size = Int(info.st_size)
            self.hash = hash
        }
    }

    private static let verified = Mutex<[Data: Version]>([:])

    /// - Input: owner's exact project root and stored file-index rows.
    /// - Output: bounded, physically contained file snapshots only.
    /// - What: reconciles read-only, never follows nested links or prunes graph state.
    /// - Dependencies: POSIX descriptors, ProjectFileIndexLogic and ProjectFileScanner.
    package static func reconciled(_ stored: [FileIndexRecord], projectPath: String) -> [FileIndexRecord] {
        let root = openRootDirectory(projectPath)
        guard root >= 0 else { return [] }
        defer { _ = close(root) }
        var remaining = ProjectFileIndexLogic.defaultMaxScanBytes
        return stored.compactMap { record in
            guard let relative = relativePath(record.path, root: projectPath),
                  let parts = components(relative) else { return nil }
            let fd = openPath(from: root, parts: parts, lastIsDirectory: false)
            guard fd >= 0 else { return nil }
            defer { _ = close(fd) }
            let key = Data((projectPath + "/" + relative).utf8)
            return verifiedRecord(record, fd: fd, relative: relative, key: key, remaining: &remaining)
        }
    }

    /// - Input: byte-exact dialect of owner root and one stored path.
    /// - Output: a relative path, or nil if it is not beneath the root.
    /// - What: no lossy Unicode comparison or normalization of stored file keys.
    /// - Dependencies: UTF-8 prefix comparison.
    private static func relativePath(_ path: String, root: String) -> String? {
        guard path.hasPrefix("/") else { return path }
        let prefix = (root + "/").utf8
        guard path.utf8.starts(with: prefix) else { return nil }
        return String(decoding: path.utf8.dropFirst(prefix.count), as: UTF8.self)
    }

    /// - Input: one relative POSIX path.
    /// - Output: nonempty safe components.
    /// - What: denies NUL, empty components, traversal and dot escapes.
    /// - Dependencies: string splitting.
    private static func components(_ relative: String) -> [String]? {
        guard !relative.utf8.contains(0) else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { return nil }
        return parts.map(String.init)
    }

    /// - Input: exact stored absolute root.
    /// - Output: caller-owned open directory descriptor (caller closes it), or -1 on denial.
    /// - What: locks the physical path from filesystem root, allowing only Darwin's two fixed aliases.
    /// - Dependencies: open, openPath.
    package static func openRootDirectory(_ path: String) -> Int32 {
        guard path.hasPrefix("/"), let raw = components(String(path.dropFirst())) else { return -1 }
        var parts = raw
        #if canImport(Darwin)
        if parts.first == "tmp" || parts.first == "var" {
            parts.insert("private", at: 0)
        }
        #endif
        let filesystem = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard filesystem >= 0 else { return -1 }
        defer { _ = close(filesystem) }
        return openPath(from: filesystem, parts: parts, lastIsDirectory: true)
    }

    /// - Input: retained directory, safe components, final object type.
    /// - Output: caller-owned final descriptor; every intermediate descriptor is closed.
    /// - What: rejects symlink components during actual open, not an earlier path test.
    /// - Dependencies: openat and close.
    private static func openPath(from root: Int32, parts: [String], lastIsDirectory: Bool) -> Int32 {
        var directory = openat(root, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, mode_t(0))
        guard directory >= 0 else { return -1 }
        for (index, part) in parts.enumerated() {
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC
                | ((index < parts.count - 1 || lastIsDirectory) ? O_DIRECTORY : O_NONBLOCK)
            let next = openat(directory, part, flags, mode_t(0))
            _ = close(directory)
            guard next >= 0 else { return -1 }
            directory = next
        }
        return directory
    }

    /// - Input: exact file descriptor, record, byte-exact cache key and remaining byte budget.
    /// - Output: verified record from this file, or nil for unavailable/changed files.
    /// - What: reuse only the same inode/ctime/hash, otherwise bounded read and post-check the descriptor.
    /// - Dependencies: fstat, FileHandle and ProjectFileScanner.
    private static func verifiedRecord(_ record: FileIndexRecord, fd: Int32, relative: String, key: Data,
                                       remaining: inout Int) -> FileIndexRecord? {
        var before = stat()
        guard fstat(fd, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_size >= 0 else { return nil }
        let size = Int(before.st_size)
        guard ProjectFileIndexLogic.shouldIndex(relativePath: relative, size: size) else { return nil }
        let prior = Version(before, hash: record.hash)
        if size == record.size, verified.withLock({ $0[key] }) == prior { return record }
        guard size <= remaining else { return nil }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let data = try handle.read(upToCount: size + 1) ?? Data()
            var after = stat()
            guard data.count == size, fstat(fd, &after) == 0,
                  prior == Version(after, hash: record.hash) else { return nil }
            remaining -= data.count
            let hash = ProjectFileScanner.hash(of: data)
            verified.withLock { cache in
                if cache.count >= ProjectFileIndexLogic.defaultMaxIndexRecords, cache[key] == nil {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[key] = Version(after, hash: hash)
            }
            #if canImport(Darwin)
            let modified = after.st_mtimespec
            #else
            let modified = after.st_mtim
            #endif
            let mtime = Double(modified.tv_sec) + Double(modified.tv_nsec) / 1_000_000_000
            if hash == record.hash, size == record.size, mtime == record.lastModified { return record }
            let prefix = data.prefix(ProjectFileIndexLogic.defaultIndexSearchableTextMaxBytes)
            return FileIndexRecord(path: record.path, hash: hash, size: size, lastModified: mtime,
                                   language: record.language,
                                   searchableText: prefix.contains(0) ? nil : String(decoding: prefix, as: UTF8.self))
        } catch {
            return nil
        }
    }
}
