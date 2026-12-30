import Foundation
import MyCoderCore
import MyCoderStorage
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A read-only descriptor bound to the exact opened TODO project directory.
/// Directory enumeration remains unchanged; content reads require this receipt.
final class ProjectTodoBoundedReader {
    enum Outcome: Equatable {
        case data(Data)
        case missing
        case refused(consumed: Int)
    }

    fileprivate struct FileStamp: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let bytes: off_t
        let modified: Int64
        let modifiedNanos: Int64
        let changed: Int64
        let changedNanos: Int64

        init?(_ info: stat) {
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  info.st_size >= 0, info.st_nlink == 1 else { return nil }
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
            bytes = info.st_size
            #if canImport(Darwin)
            modified = Int64(info.st_mtimespec.tv_sec)
            modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
            changed = Int64(info.st_ctimespec.tv_sec)
            changedNanos = Int64(info.st_ctimespec.tv_nsec)
            #else
            modified = Int64(info.st_mtim.tv_sec)
            modifiedNanos = Int64(info.st_mtim.tv_nsec)
            changed = Int64(info.st_ctim.tv_sec)
            changedNanos = Int64(info.st_ctim.tv_nsec)
            #endif
        }
    }

    /// Physical, content-free evidence from a single bounded owned manifest read.
    struct StackManifestWitness: Equatable, Sendable {
        fileprivate let rootDevice: UInt64
        fileprivate let rootInode: UInt64
        fileprivate let file: FileStamp
        let relativePath: Data
        let sha256: String
    }

    private struct DirectoryLink {
        let parent: Int32
        let name: String
        let descriptor: Int32
    }

    private struct OpenedFile {
        let directories: [DirectoryLink]
        let parent: Int32
        let leaf: String
        let descriptor: Int32
        let stamp: FileStamp
    }

    private enum OfferedFile {
        case opened(OpenedFile)
        case missing
        case refused
    }

    private enum RootPolicyStamp: Equatable {
        case absent
        case present(FileStamp)
    }

    private let rootFD: Int32
    private let rootURL: URL
    private var capturedRootPolicy: RootPolicyStamp?

    init?(root: URL, exactOwnedRoot: String? = nil) {
        let fd: Int32
        if let exactOwnedRoot {
            // An admitted root is already the saved owner. Do not resolve
            // an arbitrary symlink in its path before opening it.
            guard root.path.utf8.elementsEqual(exactOwnedRoot.utf8) else { return nil }
            fd = OwnedPointGraphFiles.openRootDirectory(exactOwnedRoot)
        } else {
            fd = root.withUnsafeFileSystemRepresentation { path in
                guard let path else { return Int32(-1) }
                return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
        }
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            _ = close(fd)
            return nil
        }
        rootFD = fd
        rootURL = root
    }

    deinit { _ = close(rootFD) }

    /// - Input: the enumerated project root URL.
    /// - Output: whether the current path still names the exact open directory.
    /// - What: stop scanning after root replacement; never follow a new root.
    /// - Dependencies: fstat and lstat on the existing read-only descriptor.
    func stillOwnsRoot(_ root: URL) -> Bool {
        var opened = stat()
        var current = stat()
        return fstat(rootFD, &opened) == 0 && root.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return lstat(path, &current) == 0 && current.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                && current.st_dev == opened.st_dev && current.st_ino == opened.st_ino
        }
    }

    /// - Input: already-opened exact root.
    /// - Output: absent policy or the regular, unshared named policy's exact metadata stamp.
    /// - What: observe only metadata; unsafe or inaccessible policy is not absence.
    /// - Dependencies: fstatat with AT_SYMLINK_NOFOLLOW and FileStamp.
    private func rootPolicyStamp() -> RootPolicyStamp? {
        guard stillOwnsRoot(rootURL) else { return nil }
        var info = stat()
        let result = fstatat(rootFD, ".gitignore", &info, AT_SYMLINK_NOFOLLOW)
        if result != 0 { return errno == ENOENT ? .absent : nil }
        guard let stamp = FileStamp(info) else { return nil }
        return .present(stamp)
    }

    /// - Input: the policy already captured by the calling scan.
    /// - Output: false when a root ignore file or its absence changed.
    /// - What: deny later content under an uncaptured replacement policy; direct reader fixtures remain independent.
    /// - Dependencies: rootPolicyStamp and capturedRootPolicy.
    func stillOwnsRootPolicy() -> Bool {
        guard let capturedRootPolicy else { return true }
        return rootPolicyStamp() == capturedRootPolicy
    }

    /// - Input: one bounded root-local ignore policy read.
    /// - Output: bytes or absence accompanied by a retained exact metadata receipt.
    /// - What: compare the named policy before/after the descriptor read and retain only a matching result.
    /// - Dependencies: rootPolicyStamp and the existing bounded read path.
    func captureRootIgnorePolicy(limit: Int) -> Outcome {
        guard capturedRootPolicy == nil, let initial = rootPolicyStamp() else { return .refused(consumed: 0) }
        switch initial {
        case .absent:
            guard rootPolicyStamp() == initial else { return .refused(consumed: 0) }
            capturedRootPolicy = initial
            return .missing
        case .present(let expected):
            // Bind the actual opened descriptor to the initial policy, not
            // two path observations around an independently opened file.
            let outcome = read(relativePath: ".gitignore", limit: limit,
                               expectedStamp: expected, afterOpening: {})
            guard rootPolicyStamp() == initial else { return .refused(consumed: limit) }
            switch outcome {
            case .data:
                capturedRootPolicy = initial
                return outcome
            case .refused:
                return outcome
            case .missing:
                return .refused(consumed: 0)
            }
        }
    }

    /// - Input: one opened directory and its retained parent/name.
    /// - Output: true only for the same named, non-symlink directory.
    /// - What: detect a moved or substituted ancestor before and after any file read.
    /// - Dependencies: fstat and fstatat with AT_SYMLINK_NOFOLLOW.
    private func matchesDirectory(_ link: DirectoryLink) -> Bool {
        var named = stat()
        var opened = stat()
        let namedResult = link.name.withCString {
            fstatat(link.parent, $0, &named, AT_SYMLINK_NOFOLLOW)
        }
        return namedResult == 0 && fstat(link.descriptor, &opened) == 0
            && named.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && named.st_dev == opened.st_dev && named.st_ino == opened.st_ino
    }

    /// - Input: one already-opened non-root directory descriptor.
    /// - Output: true only when it has no named .gitignore entry.
    /// - What: metadata only; any policy, link or metadata error prevents candidate content reads.
    /// - Dependencies: fstatat with AT_SYMLINK_NOFOLLOW.
    private func nestedIgnoreAbsent(in directory: Int32) -> Bool {
        var info = stat()
        return fstatat(directory, ".gitignore", &info, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT
    }

    /// - Input: one literal enumerated child directory.
    /// - Output: true only for an exact owned chain without a nested ignore marker.
    /// - What: allow the enumerator to skip an uncertain subtree without opening policy/file content.
    /// - Dependencies: retained no-follow directory descriptors and metadata-only marker checks.
    func nestedIgnoreAbsent(relativeDirectory: String) -> Bool {
        let parts = relativeDirectory.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) }),
              stillOwnsRoot(rootURL), stillOwnsRootPolicy() else { return false }
        var parent = rootFD
        var links = [DirectoryLink]()
        defer { for link in links.reversed() { _ = close(link.descriptor) } }
        for component in parts {
            let name = String(component)
            let next = name.withCString {
                openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, mode_t(0))
            }
            guard next >= 0 else { return false }
            let link = DirectoryLink(parent: parent, name: name, descriptor: next)
            links.append(link)
            guard matchesDirectory(link), nestedIgnoreAbsent(in: next) else { return false }
            parent = next
        }
        return stillOwnsRoot(rootURL) && stillOwnsRootPolicy() && links.allSatisfy {
            matchesDirectory($0) && nestedIgnoreAbsent(in: $0.descriptor)
        }
    }

    /// - Input: an opened file and retained named ownership chain.
    /// - Output: true only while root, ancestors, named leaf and descriptor still match.
    /// - What: reject changed, shared or redirected files without a path-level content reread.
    /// - Dependencies: exact regular-file stamps including link count, size and timestamps.
    private func matchesFile(_ file: OpenedFile) -> Bool {
        guard stillOwnsRoot(rootURL), stillOwnsRootPolicy(), file.directories.allSatisfy({
            matchesDirectory($0) && nestedIgnoreAbsent(in: $0.descriptor)
        }) else { return false }
        var named = stat()
        var opened = stat()
        let namedResult = file.leaf.withCString {
            fstatat(file.parent, $0, &named, AT_SYMLINK_NOFOLLOW)
        }
        return namedResult == 0 && fstat(file.descriptor, &opened) == 0
            && FileStamp(named) == file.stamp && FileStamp(opened) == file.stamp
    }

    /// - Input: a literal enumerated relative path, never an absolute or parent path.
    /// - Output: one file and the complete retained no-follow directory chain.
    /// - What: reject nonregular and hardlinked leaves before any content read; no creation or write access.
    /// - Dependencies: openat, fstatat, O_NOFOLLOW, O_DIRECTORY, O_NONBLOCK and close.
    private func openRelative(_ relativePath: String) -> OfferedFile {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) }),
              let leaf = parts.last else { return .refused }
        var parent = rootFD
        var links = [DirectoryLink]()
        var needsClose = true
        defer {
            if needsClose {
                for link in links.reversed() { _ = close(link.descriptor) }
            }
        }
        for component in parts.dropLast() {
            let name = String(component)
            let next = name.withCString {
                openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC, mode_t(0))
            }
            guard next >= 0 else { return errno == ENOENT ? .missing : .refused }
            let link = DirectoryLink(parent: parent, name: name, descriptor: next)
            links.append(link)
            guard matchesDirectory(link), nestedIgnoreAbsent(in: next) else { return .refused }
            parent = next
        }
        let name = String(leaf)
        var named = stat()
        let namedResult = name.withCString { fstatat(parent, $0, &named, AT_SYMLINK_NOFOLLOW) }
        guard namedResult == 0 else { return errno == ENOENT ? .missing : .refused }
        guard let stamp = FileStamp(named) else { return .refused }
        // Nonblocking admission prevents a concurrently substituted FIFO
        // from hanging the scan before its descriptor type is verified.
        let fd = name.withCString {
            openat(parent, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0))
        }
        guard fd >= 0 else { return errno == ENOENT ? .missing : .refused }
        let file = OpenedFile(directories: links, parent: parent, leaf: name, descriptor: fd, stamp: stamp)
        guard matchesFile(file) else {
            _ = close(fd)
            return .refused
        }
        needsClose = false
        return .opened(file)
    }

    /// - Input: project-relative path and a positive remaining byte allowance.
    /// - Output: complete same-descriptor regular-file bytes, missing or bounded refusal.
    /// - What: check exact ownership and file stamp before and after, retaining no prefix of an edited file.
    /// - Dependencies: bounded read, name/descriptor receipt and FileHandle.read(upToCount:).
    func read(relativePath: String, limit: Int) -> Outcome {
        read(relativePath: relativePath, limit: limit, afterOpening: {})
    }

    /// - Input: one already indexed project-relative standard manifest path.
    /// - Output: complete live bytes and their exact read-only root/file/hash witness, or nil.
    /// - What: reuse the same bounded, no-follow descriptor read; no search, write or version inference.
    /// - Dependencies: read, FileStamp, original root descriptor and SHA-256.
    func readStackManifest(relativePath: String) -> (bytes: Data, witness: StackManifestWitness)? {
        var captured: FileStamp?
        let result = read(relativePath: relativePath, limit: 16_384,
                          onVerified: { captured = $0 }, afterOpening: {})
        guard case let .data(bytes) = result, let captured, stillOwnsRoot(rootURL) else { return nil }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0 else { return nil }
        return (bytes, .init(rootDevice: UInt64(truncatingIfNeeded: rootInfo.st_dev),
            rootInode: UInt64(truncatingIfNeeded: rootInfo.st_ino), file: captured,
            relativePath: Data(relativePath.utf8), sha256: VersionedSkillCatalogIdentity.digest(bytes)))
    }

    #if DEBUG
    /// - Input: exact synthetic path and a deterministic fixture mutation between admission and read.
    /// - Output: the same production read receipt, never a different path or descriptor.
    /// - What: tests can demonstrate that replacement is refused before any bytes are read.
    /// - Dependencies: private shared read path.
    func readForTesting(relativePath: String, limit: Int, afterOpening: () -> Void) -> Outcome {
        let namespace = rootURL.deletingLastPathComponent()
        let temporaryRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        guard TestRunDetector.isRunningTests, rootURL.lastPathComponent == "project",
              UUID(uuidString: namespace.lastPathComponent) != nil,
              namespace.deletingLastPathComponent().standardizedFileURL.path.utf8
                .elementsEqual(temporaryRoot.path.utf8) else {
            return .refused(consumed: 0)
        }
        return read(relativePath: relativePath, limit: limit, afterOpening: afterOpening)
    }
    #endif

    /// - Input: relative path, byte bound and a no-op production callback.
    /// - Output: a complete, unchanged owned file or an accounted refusal.
    /// - What: bound actual reads and revalidate the retained names/descriptor before returning any content.
    /// - Dependencies: openRelative, matchesFile and FileHandle.
    private func read(relativePath: String, limit: Int, expectedStamp: FileStamp? = nil,
                      onVerified: ((FileStamp) -> Void)? = nil, afterOpening: () -> Void) -> Outcome {
        guard limit > 0, limit <= 512 * 1024, stillOwnsRoot(rootURL), stillOwnsRootPolicy() else {
            return .refused(consumed: 0)
        }
        let file: OpenedFile
        switch openRelative(relativePath) {
        case .opened(let opened): file = opened
        case .missing: return .missing
        case .refused: return .refused(consumed: 0)
        }
        defer {
            _ = close(file.descriptor)
            for link in file.directories.reversed() { _ = close(link.descriptor) }
        }
        guard expectedStamp == nil || expectedStamp == file.stamp else { return .refused(consumed: 0) }
        afterOpening()
        guard matchesFile(file), file.stamp.bytes <= off_t(limit) else { return .refused(consumed: 0) }
        let handle = FileHandle(fileDescriptor: file.descriptor, closeOnDealloc: false)
        var bytes = Data()
        bytes.reserveCapacity(Int(file.stamp.bytes))
        do {
            while bytes.count < limit {
                guard !Task.isCancelled else { return .refused(consumed: bytes.count) }
                let remaining = limit - bytes.count
                guard let next = try handle.read(upToCount: min(remaining, 64 * 1024)), !next.isEmpty else { break }
                guard next.count <= remaining else { return .refused(consumed: limit) }
                bytes.append(next)
            }
        } catch {
            // A failed read might have consumed bytes: charge the entire allowance.
            return .refused(consumed: limit)
        }
        guard file.stamp.bytes == off_t(bytes.count), matchesFile(file) else {
            return .refused(consumed: bytes.count)
        }
        onVerified?(file.stamp)
        return .data(bytes)
    }
}
