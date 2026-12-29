import Foundation
import Testing
@testable import MyCoderServices

@Suite("Project TODO descriptor and byte bound")
struct ProjectTodoBoundedReaderTests {
    @Test("Actual descriptor rejects last/intermediate links, parent paths and oversized contents")
    func boundedNoFollow() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("project")
        let outside = parent.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: parent) } catch { Issue.record(error) } }
        let secret = outside.appendingPathComponent("foreign.txt")
        try "TODO foreign".write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked-dir"), withDestinationURL: outside)
        try FileManager.default.linkItem(at: secret, to: root.appendingPathComponent("hardlink.txt"))
        let exact = Data("TODO own".utf8)
        try exact.write(to: root.appendingPathComponent("own.txt"))
        try Data(repeating: 65, count: 65_537).write(to: root.appendingPathComponent("oversize.txt"))
        let reader = try #require(ProjectTodoBoundedReader(root: root.resolvingSymlinksInPath()))
        #expect(reader.stillOwnsRoot(root.resolvingSymlinksInPath()))
        #expect(reader.read(relativePath: "own.txt", limit: exact.count) == .data(exact))
        #expect(reader.read(relativePath: "own.txt", limit: exact.count - 1) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "oversize.txt", limit: 65_536) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "link.txt", limit: 512) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "hardlink.txt", limit: 512) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "linked-dir/foreign.txt", limit: 512) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "../outside/foreign.txt", limit: 512) == .refused(consumed: 0))
        #expect(reader.read(relativePath: secret.path, limit: 512) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "./own.txt", limit: 512) == .refused(consumed: 0))
        #expect(reader.read(relativePath: "missing.txt", limit: 512) == .missing)
        #expect(reader.read(relativePath: "own.txt", limit: 512 * 1024 + 1) == .refused(consumed: 0))
    }

    @Test("An open directory never reads a replacement root or a swapped final symlink")
    func replacementRoot() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("project")
        let old = parent.appendingPathComponent("original")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: parent) } catch { Issue.record(error) } }
        let name = "entry.txt"
        let own = Data("TODO prior".utf8)
        try own.write(to: root.appendingPathComponent(name))
        let reader = try #require(ProjectTodoBoundedReader(root: root.resolvingSymlinksInPath()))
        try FileManager.default.moveItem(at: root, to: old)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let foreign = root.appendingPathComponent(name)
        try "TODO replacement".write(to: foreign, atomically: true, encoding: .utf8)
        #expect(!reader.stillOwnsRoot(root.resolvingSymlinksInPath()))
        #expect(reader.read(relativePath: name, limit: 512) == .refused(consumed: 0))
        let oldLeaf = old.appendingPathComponent(name)
        try FileManager.default.removeItem(at: oldLeaf)
        try FileManager.default.createSymbolicLink(at: oldLeaf, withDestinationURL: foreign)
        #expect(reader.read(relativePath: name, limit: 512) == .refused(consumed: 0))
    }

    #if DEBUG
    @Test("A descriptor's named ancestor replacement and same-size file edit refuse before reading bytes")
    func deterministicReplacement() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("project")
        let child = root.appendingPathComponent("child")
        let outside = parent.appendingPathComponent("outside")
        let moved = parent.appendingPathComponent("moved-child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: parent) } catch { Issue.record(error) } }
        let actual = child.appendingPathComponent("entry.txt")
        let foreign = outside.appendingPathComponent("entry.txt")
        try "TODO owned".write(to: actual, atomically: true, encoding: .utf8)
        try "TODO foreign".write(to: foreign, atomically: true, encoding: .utf8)
        let reader = try #require(ProjectTodoBoundedReader(root: root.resolvingSymlinksInPath()))
        var replaced = false
        let ancestor = reader.readForTesting(relativePath: "child/entry.txt", limit: 512) {
            do {
                try FileManager.default.moveItem(at: child, to: moved)
                try FileManager.default.createSymbolicLink(at: child, withDestinationURL: outside)
                replaced = true
            } catch { Issue.record(error) }
        }
        #expect(replaced && ancestor == .refused(consumed: 0))
        let leaf = root.appendingPathComponent("edit.txt")
        try Data("TODO first".utf8).write(to: leaf)
        var edited = false
        let sameSize = reader.readForTesting(relativePath: "edit.txt", limit: 512) {
            do {
                try Data("TODO other".utf8).write(to: leaf)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                    ofItemAtPath: leaf.path)
                edited = true
            } catch { Issue.record(error) }
        }
        #expect(edited && sameSize == .refused(consumed: 0))
    }
    #endif

    @Test("Complex root ignore policy refuses all candidate content rather than under-excluding",
          arguments: ["a/b/", "!ignored.txt", "name*", "/anchored.txt", " leading-space.txt",
                      "\u{FEFF}ignored.txt", "normal.txt\n\u{FEFF}ignored.txt", "a\u{2028}ignored.txt", "foo\tbar"])
    func unsupportedIgnorePattern(pattern: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        try Data((pattern + "\n").utf8).write(to: root.appendingPathComponent(".gitignore"), options: .atomic)
        try "TODO must not be read under uncertain policy".write(
            to: root.appendingPathComponent("visible.swift"), atomically: true, encoding: .utf8)
        let report = ProjectTodoSearch.scan(directory: root.path, filter: "")
        #expect(report.partial && report.files == 0 && report.lines.isEmpty)
    }

    @Test("Nested ignore metadata omits its subtree, preserving supported root-local results")
    func nestedIgnoreMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = root.appendingPathComponent("nested")
        let safe = root.appendingPathComponent("safe")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: safe, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        try "ignored/\n*.tmp\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "secret.txt\n".write(to: nested.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "TODO nested private".write(to: nested.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try "TODO nested otherwise valid".write(to: nested.appendingPathComponent("public.swift"), atomically: true, encoding: .utf8)
        try "TODO root".write(to: root.appendingPathComponent("visible.swift"), atomically: true, encoding: .utf8)
        try "TODO safe nested".write(to: safe.appendingPathComponent("work.swift"), atomically: true, encoding: .utf8)
        try "TODO ignored extension".write(to: safe.appendingPathComponent("ignored.tmp"), atomically: true, encoding: .utf8)
        let reader = try #require(ProjectTodoBoundedReader(root: root.resolvingSymlinksInPath()))
        #expect(!reader.nestedIgnoreAbsent(relativeDirectory: "nested"))
        #expect(reader.nestedIgnoreAbsent(relativeDirectory: "safe"))
        #expect(reader.read(relativePath: "nested/secret.txt", limit: 512) == .refused(consumed: 0))
        let report = ProjectTodoSearch.scan(directory: root.path, filter: "")
        #expect(report.partial && report.files == 2)
        #expect(Set(report.lines) == ["visible.swift:1: TODO root", "safe/work.swift:1: TODO safe nested"])
    }

    @Test("A captured absent or present root ignore policy denies content after replacement",
          arguments: [false, true])
    func rootPolicyMutation(present: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
        let policy = root.appendingPathComponent(".gitignore")
        let initial = Data("other.txt\n".utf8)
        if present { try initial.write(to: policy) }
        try "TODO root".write(to: root.appendingPathComponent("visible.swift"), atomically: true, encoding: .utf8)
        let reader = try #require(ProjectTodoBoundedReader(root: root.resolvingSymlinksInPath()))
        #expect(reader.captureRootIgnorePolicy(limit: 64 * 1024) == (present ? .data(initial) : .missing))
        #expect(reader.stillOwnsRootPolicy())
        try Data("visible.swift\n".utf8).write(to: policy, options: .atomic)
        #expect(!reader.stillOwnsRootPolicy())
        #expect(reader.read(relativePath: "visible.swift", limit: 512) == .refused(consumed: 0))
    }

    @Test("A redirected ignore policy fails closed before reading candidate project text")
    func unsafeIgnoreFile() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: parent) } catch { Issue.record(error) } }
        let outside = parent.appendingPathComponent("outside.ignore")
        try "ignored.txt\n".write(to: outside, atomically: true, encoding: .utf8)
        try "TODO should not be exposed".write(to: root.appendingPathComponent("ignored.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".gitignore"), withDestinationURL: outside)
        let report = ProjectTodoSearch.scan(directory: root.path, filter: "")
        #expect(report.lines.isEmpty && report.files == 0 && report.partial)
        let ignore = root.appendingPathComponent(".gitignore")
        try FileManager.default.removeItem(at: ignore)
        try (Data("ignored.txt".utf8) + Data([0])).write(to: ignore)
        let malformed = ProjectTodoSearch.scan(directory: root.path, filter: "")
        #expect(malformed.lines.isEmpty && malformed.files == 0 && malformed.partial)
    }
}
