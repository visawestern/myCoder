import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import MyCoderStorageTestSupport

struct TestDatabaseScratchTests {
    @Test("Concurrent aliases get one scratch home per normalized project")
    func concurrentHomesAreStableAndSeparate() async throws {
        let dir = try TestDatabaseScratch.directory("parallel-homes")
        defer { TestDatabaseScratch.cleanup(dir) }
        let left = dir.appendingPathComponent("left").path
        let right = dir.appendingPathComponent("right").path

        let homes = await withTaskGroup(of: (Int, URL).self, returning: [Int: Set<URL>].self) { group in
            for index in 0..<64 {
                group.addTask {
                    let lane = index % 2
                    let path = lane == 0 ? left : right
                    let spelling = index % 4 < 2 ? path : path + "/./child/.."
                    return (lane, TestDatabaseScratch.home(forProjectPath: spelling))
                }
            }
            var results: [Int: Set<URL>] = [:]
            for await (lane, home) in group {
                results[lane, default: []].insert(home)
            }
            return results
        }
        let leftHome = try #require(homes[0]?.first)
        let rightHome = try #require(homes[1]?.first)
        #expect(homes[0]?.count == 1)
        #expect(homes[1]?.count == 1)
        #expect(leftHome != rightHome)
        #expect(FileManager.default.fileExists(atPath: leftHome.path))
        #expect(FileManager.default.fileExists(atPath: rightHome.path))
        defer {
            TestDatabaseScratch.cleanup(leftHome)
            TestDatabaseScratch.cleanup(rightHome)
        }
        #expect(TestDatabaseScratch.home(forProjectPath: left) == leftHome)
        #expect(TestDatabaseScratch.home(forProjectPath: right) == rightHome)
    }

    @Test("Storage fixture parent is an exclusive physical child of explicit runner scratch")
    func explicitPhysicalRoot() throws {
        let supplied = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
        let parentPointer = try #require(supplied.withCString { realpath($0, nil) })
        defer { free(parentPointer) }
        let parent = String(cString: parentPointer)
        let root = TestDatabaseScratch.runnerRoot
        #expect(root.deletingLastPathComponent().path.utf8.elementsEqual(parent.utf8))
        var info = stat()
        let status = root.path.withCString { lstat($0, &info) }
        #expect(status == 0 && info.st_uid == geteuid())
        #expect(info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR))
        #expect(info.st_mode & mode_t(0o7777) == mode_t(0o700))
        #expect(TestDatabaseScratch.runnerRoot == root)
    }

    @Test("Cleanup refuses a nested or unregistered path and removes only the registered root")
    func cleanupOnlyExactRegisteredChild() throws {
        let root = try TestDatabaseScratch.directory("cleanup-nested")
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        let marker = nested.appendingPathComponent("marker")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data("owned".utf8).write(to: marker, options: .withoutOverwriting)
        defer { if FileManager.default.fileExists(atPath: root.path) { TestDatabaseScratch.cleanup(root) } }
        #expect(try !TestDatabaseScratch.cleanupOwned(nested))
        #expect(try !TestDatabaseScratch.cleanupOwned(TestDatabaseScratch.runnerRoot))
        #expect(try Data(contentsOf: marker) == Data("owned".utf8))
        #expect(try TestDatabaseScratch.cleanupOwned(root))
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(try !TestDatabaseScratch.cleanupOwned(root))
    }

    @Test("Replaced directory and symlink cannot transfer cleanup authority", arguments: [false, true])
    func cleanupRefusesReplacedChild(symlink: Bool) throws {
        let fm = FileManager.default
        let root = try TestDatabaseScratch.directory("cleanup-original")
        let victim = try TestDatabaseScratch.directory("cleanup-victim")
        let victimMarker = victim.appendingPathComponent("must-survive")
        try Data("unrelated fixture".utf8).write(to: victimMarker, options: .withoutOverwriting)
        let moved = TestDatabaseScratch.runnerRoot.appendingPathComponent("moved-original-" + UUID().uuidString)
        try fm.moveItem(at: root, to: moved)
        var replacementIdentity: (dev_t, ino_t)?
        defer {
            // Remove only the synthetic replacement we actually installed,
            // then restore the original inode before invoking owned cleanup.
            var current = stat()
            let observed = root.path.withCString { lstat($0, &current) }
            if let replacementIdentity, observed == 0,
               current.st_dev == replacementIdentity.0, current.st_ino == replacementIdentity.1 {
                try? fm.removeItem(at: root)
            }
            if !fm.fileExists(atPath: root.path), fm.fileExists(atPath: moved.path) {
                try? fm.moveItem(at: moved, to: root)
            }
            do {
                if try !TestDatabaseScratch.cleanupOwned(root) {
                    Issue.record("Original fixture could not be restored")
                }
            } catch { Issue.record("Original fixture cleanup refused: \(error)") }
            TestDatabaseScratch.cleanup(victim)
        }
        if symlink {
            try fm.createSymbolicLink(at: root, withDestinationURL: victim)
        } else {
            try fm.createDirectory(at: root, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        var replacement = stat()
        let status = root.path.withCString { lstat($0, &replacement) }
        try #require(status == 0)
        replacementIdentity = (replacement.st_dev, replacement.st_ino)
        if !symlink {
            try Data("replacement".utf8).write(to: root.appendingPathComponent("replacement-marker"),
                                               options: .withoutOverwriting)
        }
        #expect(throws: (any Error).self) { _ = try TestDatabaseScratch.cleanupOwned(root) }
        #expect(try Data(contentsOf: victimMarker) == Data("unrelated fixture".utf8))
        #expect(fm.fileExists(atPath: moved.path))
        if symlink {
            #expect(try fm.destinationOfSymbolicLink(atPath: root.path) == victim.path)
        } else {
            #expect(try Data(contentsOf: root.appendingPathComponent("replacement-marker")) == Data("replacement".utf8))
        }
    }
}
