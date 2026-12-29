import Foundation
import MyCoderCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Bound command-file reads to one owner-provided app home. Never follow a
/// replacement symlink between checking the directory entry and reading it.
enum OwnedCommandTemplateReader {
    static let maximumBytes = 2 * 1024 * 1024

    private struct Stamp: Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let mode: UInt32
        let links: UInt64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ info: stat) {
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
            size = Int64(info.st_size)
            mode = UInt32(info.st_mode)
            links = UInt64(truncatingIfNeeded: info.st_nlink)
            #if canImport(Darwin)
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
            #elseif canImport(Glibc)
            modifiedSeconds = Int64(info.st_mtim.tv_sec)
            modifiedNanoseconds = Int64(info.st_mtim.tv_nsec)
            changedSeconds = Int64(info.st_ctim.tv_sec)
            changedNanoseconds = Int64(info.st_ctim.tv_nsec)
            #endif
        }

        var isRegular: Bool { mode & UInt32(S_IFMT) == UInt32(S_IFREG) }
        var isDirectory: Bool { mode & UInt32(S_IFMT) == UInt32(S_IFDIR) }

        /// - Input: another directory stamp.
        /// - Output: true for the same actual directory, regardless of its content timestamps.
        /// - What: directory changes in unrelated entries do not become file identity changes.
        /// - Dependencies: POSIX device and inode.
        func sameDirectory(as other: Stamp) -> Bool {
            isDirectory && other.isDirectory && device == other.device && inode == other.inode
        }
    }

    /// - Input: canonical owner home, validated name and optional synthetic test seam.
    /// - Output: unmodified UTF-8 file text, or nil if no longer owned or within budget.
    /// - What: open each managed directory without following a link; compare the named
    ///   file with its actual descriptor before and after a bounded read.
    /// - Dependencies: openat, fstatat, fstat and FileHandle.
    static func read(name: String, homeDirectory: URL,
                     afterObservation: (() throws -> Void)? = nil) -> String? {
        precondition(afterObservation == nil || TestRunDetector.isRunningTests)
        guard !name.isEmpty, CommandFileManager.sanitized(name: name).utf8.elementsEqual(name.utf8),
              homeDirectory.isFileURL else { return nil }
        let homePath = homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        guard let homeObserved = pathStamp(homePath), homeObserved.isDirectory else { return nil }
        let home = open(homePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard home >= 0 else { return nil }
        defer { _ = close(home) }
        guard let openedHome = descriptorStamp(home), homeObserved.sameDirectory(as: openedHome) else { return nil }
        let app = openat(home, MyCoderPaths.appDirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, mode_t(0))
        guard app >= 0 else { return nil }
        defer { _ = close(app) }
        let commands = openat(app, CommandFileManager.directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, mode_t(0))
        guard commands >= 0 else { return nil }
        defer { _ = close(commands) }
        guard namedDirectoryMatches(home, MyCoderPaths.appDirName, app),
              namedDirectoryMatches(app, CommandFileManager.directoryName, commands) else { return nil }

        let filename = name + ".md"
        guard let observed = namedStamp(commands, filename), observed.isRegular, observed.links == 1,
              observed.size >= 0, observed.size <= Int64(maximumBytes) else { return nil }
        do { try afterObservation?() } catch { return nil }
        let fd = openat(commands, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0))
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        guard descriptorStamp(fd) == observed, namedStamp(commands, filename) == observed else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var data = Data()
        do {
            while data.count <= maximumBytes {
                let remaining = maximumBytes + 1 - data.count
                let chunk = try handle.read(upToCount: min(64 * 1024, remaining)) ?? Data()
                if chunk.isEmpty { break }
                data.append(chunk)
            }
        } catch { return nil }
        guard data.count <= maximumBytes, Int64(data.count) == observed.size,
              descriptorStamp(fd) == observed, namedStamp(commands, filename) == observed,
              let currentHome = pathStamp(homePath), homeObserved.sameDirectory(as: currentHome),
              namedDirectoryMatches(home, MyCoderPaths.appDirName, app),
              namedDirectoryMatches(app, CommandFileManager.directoryName, commands) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// - Input: canonical owner home before open or after read.
    /// - Output: its no-follow directory entry stamp.
    /// - What: a changed owner directory cannot silently retain a retired descriptor.
    /// - Dependencies: lstat.
    private static func pathStamp(_ path: String) -> Stamp? {
        var info = stat()
        return lstat(path, &info) == 0 ? Stamp(info) : nil
    }

    /// - Input: already opened read-only descriptor.
    /// - Output: its current identity and metadata.
    /// - What: compare the actual file object without following a replacement name.
    /// - Dependencies: fstat.
    private static func descriptorStamp(_ fd: Int32) -> Stamp? {
        var info = stat()
        return fstat(fd, &info) == 0 ? Stamp(info) : nil
    }

    /// - Input: directory descriptor and literal child name.
    /// - Output: a no-follow stamp for the exact named entry.
    /// - What: a symbolic link cannot be misrepresented as its regular target.
    /// - Dependencies: fstatat.
    private static func namedStamp(_ directory: Int32, _ name: String) -> Stamp? {
        var info = stat()
        return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? Stamp(info) : nil
    }

    /// - Input: parent descriptor, literal child name and already opened child directory.
    /// - Output: whether the named directory still owns the opened descriptor.
    /// - What: reject a directory replacement before returning any file text.
    /// - Dependencies: namedStamp and descriptorStamp.
    private static func namedDirectoryMatches(_ parent: Int32, _ name: String, _ directory: Int32) -> Bool {
        guard let named = namedStamp(parent, name), let opened = descriptorStamp(directory) else { return false }
        return named.sameDirectory(as: opened)
    }
}
