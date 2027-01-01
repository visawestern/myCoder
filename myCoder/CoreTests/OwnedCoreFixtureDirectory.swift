import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A core fixture owns only a unique child of the test runner's explicit
/// physical scratch directory. It has no app profile or preference domain.
struct OwnedCoreFixtureDirectory {
    let root: URL
    private let device: dev_t
    private let inode: ino_t
    private let owner: uid_t

    private enum Failure: Error {
        case invalidScratch, couldNotAllocate, ownershipChanged
    }

    /// - Input: runner-owned MYCODER_TEST_TMP, never an ambient fallback.
    /// - Output: a new exclusive empty directory with its physical identity.
    /// - What: validates the supplied root before allocating one child.
    /// - Dependencies: checkedDirectory, mkdtemp.
    static func make() throws -> Self {
        let base = try runnerRoot()
        var template = Array(base.appendingPathComponent("mycoder-core-fixture.XXXXXX").path.utf8CString)
        let allocated = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let pointer = buffer.baseAddress, let path = mkdtemp(pointer) else { return nil }
            return String(cString: path)
        }
        guard let allocated else { throw Failure.couldNotAllocate }
        let root = URL(fileURLWithPath: allocated, isDirectory: true)
        let parent = root.deletingLastPathComponent()
        guard let physicalParent = parent.path.withCString({ realpath($0, nil) }) else {
            throw Failure.ownershipChanged
        }
        defer { free(physicalParent) }
        guard String(cString: physicalParent) == base.path else { throw Failure.ownershipChanged }
        let info = try checkedDirectory(root, uid: geteuid())
        return Self(root: root, device: info.st_dev, inode: info.st_ino, owner: info.st_uid)
    }

    /// - Input: explicit runner scratch from the verified environment.
    /// - Output: physically validated root for read-only path fixtures.
    /// - What: replaces ambient temporaryDirectory, preserving an existing root.
    /// - Dependencies: checkedDirectory.
    static func runnerRoot() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        let raw = try #require(environment["MYCODER_TEST_TMP"])
        let temporary = try #require(environment["TMPDIR"])
        let spelling = try runnerSpelling(raw)
        guard try runnerSpelling(temporary) == spelling,
              getuid() == geteuid() else { throw Failure.invalidScratch }
        let base = URL(fileURLWithPath: spelling, isDirectory: true)
        _ = try checkedDirectory(base, uid: geteuid())
        return base
    }

    /// - Input: one runner-supplied absolute root spelling.
    /// - Output: canonical system-temp spelling without a caller-controlled alias.
    /// - What: requires both runner environment variables to select the same physical private root.
    /// - Dependencies: standard system temporary aliases.
    private static func runnerSpelling(_ raw: String) throws -> String {
        let components = raw.split(separator: "/")
        guard raw.hasPrefix("/"), !raw.utf8.contains(0), !components.isEmpty,
              !components.contains("."), !components.contains("..") else {
            throw Failure.invalidScratch
        }
        let input = "/" + components.joined(separator: "/")
        #if os(macOS)
        let spelling = input.hasPrefix("/tmp/") || input.hasPrefix("/var/folders/") ? "/private" + input : input
        guard spelling.hasPrefix("/private/tmp/") || spelling.hasPrefix("/private/var/folders/"),
              getuid() != 0 else { throw Failure.invalidScratch }
        #else
        let spelling = input
        guard spelling.hasPrefix("/tmp/") || spelling.hasPrefix("/var/tmp/") else { throw Failure.invalidScratch }
        #endif
        return spelling
    }

    /// - Input: unique synthetic directory name within the owned runner root.
    /// - Output: a path that does not exist; no filesystem writes are performed.
    /// - What: retain the no-create contract of read-only fixture paths.
    /// - Dependencies: runnerRoot, lstat.
    static func absentChild(_ name: String, isDirectory: Bool = false) throws -> URL {
        guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0), name != ".", name != ".." else {
            throw Failure.invalidScratch
        }
        let base = try runnerRoot()
        let child = base.appendingPathComponent(name, isDirectory: isDirectory)
        var info = stat()
        let status = child.path.withCString { lstat($0, &info) }
        guard status == -1, errno == ENOENT else { throw Failure.ownershipChanged }
        return child
    }

    /// - Input: one expected canonical directory and its process owner.
    /// - Output: physical file identity, or explicit refusal.
    /// - What: rejects symlinks, aliases, unexpected ownership or permissions.
    /// - Dependencies: realpath, lstat.
    private static func checkedDirectory(_ url: URL, uid: uid_t) throws -> stat {
        guard let resolved = url.path.withCString({ realpath($0, nil) }) else { throw Failure.invalidScratch }
        defer { free(resolved) }
        guard String(cString: resolved) == url.path else { throw Failure.invalidScratch }
        var info = stat()
        guard url.path.withCString({ lstat($0, &info) }) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_mode & mode_t(0o7777) == mode_t(0o700),
              info.st_uid == uid else { throw Failure.invalidScratch }
        return info
    }

    /// - Input: the original captured fixture, never an arbitrary caller path.
    /// - Output: none; a cleanup refusal is a test issue.
    /// - What: removes only the same exclusive physical directory after its test.
    /// - Dependencies: checkedDirectory, FileManager.
    func remove() {
        do {
            let current = try Self.checkedDirectory(root, uid: owner)
            guard current.st_dev == device, current.st_ino == inode else { throw Failure.ownershipChanged }
            try FileManager.default.removeItem(at: root)
        } catch {
            Issue.record("Owned core fixture cleanup refused or failed: \(error)")
        }
    }
}
