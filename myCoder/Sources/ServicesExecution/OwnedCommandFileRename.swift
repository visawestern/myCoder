import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Physical identity of a regular, singly-linked managed command file.
struct OwnedCommandFileIdentity: Equatable {
    let device: UInt64
    let inode: UInt64

    /// - Input: one exact file URL.
    /// - Output: physical identity only for a regular non-symlink, non-hardlinked entry.
    /// - What: never authorize a path alias as a rollback source.
    /// - Dependencies: lstat and POSIX mode/link fields.
    static func capture(_ url: URL) -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              UInt32(info.st_mode) & UInt32(S_IFMT) == UInt32(S_IFREG), info.st_nlink == 1 else { return nil }
        return Self(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino))
    }

    /// - Input: the exact expected command name, owner directory and original bytes.
    /// - Output: true when the same physical entry and bytes are still there.
    /// - What: verify before mutation and before any rollback to avoid overwriting a replacement.
    /// - Dependencies: exact owned template reader and no-follow identity checks.
    func matches(name: String, home: URL, original: String) -> Bool {
        let url = CommandFileManager.fileURL(name: name, homeDirectory: home)
        guard Self.capture(url) == self,
              let current = OwnedCommandTemplateReader.read(name: name, homeDirectory: home),
              current.utf8.elementsEqual(original.utf8) else { return false }
        return Self.capture(url) == self
    }

    /// - Input: exact destination path.
    /// - Output: true only for a missing entry, including absence of dangling links.
    /// - What: do not treat a symlink or unexpected filesystem error as a free filename.
    /// - Dependencies: lstat and ENOENT.
    static func absent(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
    }
}

/// Exact app-owned command rename with no destructive rollback of another file.
enum OwnedCommandFileRename {
    /// - Input: original identity/bytes, exact old/new names and an atomic rewrite closure.
    /// - Output: completed rename or explicit error; destination stays disabled until success.
    /// - What: on rewrite failure move the same unmodified original back only into an empty old name.
    ///   If either endpoint was replaced, keep the existing files and report recovery required.
    /// - Dependencies: owned bounded reader, FileManager.moveItem and caller's disabled DB gate.
    static func perform(from old: String, to new: String, home: URL, identity: OwnedCommandFileIdentity,
                        original: String, fileManager: FileManager, rewrite: () throws -> Void) throws {
        let oldURL = CommandFileManager.fileURL(name: old, homeDirectory: home)
        let newURL = CommandFileManager.fileURL(name: new, homeDirectory: home)
        guard identity.matches(name: old, home: home, original: original) else { throw CommandFileError.fileChanged(old) }
        guard OwnedCommandFileIdentity.absent(newURL) else { throw CommandFileError.duplicate(new) }
        do {
            try fileManager.moveItem(at: oldURL, to: newURL)
            guard identity.matches(name: new, home: home, original: original),
                  OwnedCommandFileIdentity.absent(oldURL) else { throw CommandFileError.fileChanged(new) }
            try rewrite()
        } catch {
            if identity.matches(name: old, home: home, original: original) { throw error }
            guard identity.matches(name: new, home: home, original: original),
                  OwnedCommandFileIdentity.absent(oldURL) else { throw CommandFileError.renameRecoveryRequired(new) }
            do { try fileManager.moveItem(at: newURL, to: oldURL) }
            catch { throw CommandFileError.renameRecoveryRequired(new) }
            guard identity.matches(name: old, home: home, original: original) else {
                throw CommandFileError.renameRecoveryRequired(old)
            }
            throw error
        }
    }
}
