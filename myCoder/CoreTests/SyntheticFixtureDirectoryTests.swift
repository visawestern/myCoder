import Foundation
import Testing
import MyCoderTestSupport

@Suite("Synthetic local fixture directory")
struct SyntheticFixtureDirectoryTests {
    private enum DeliberateFailure: Error {
        case expected
    }

    @Test("Private roots, separate marker files and scoped deletion")
    func independentRoots() throws {
        let marker = Data([17, 31, 43])
        let outerRoot = try SyntheticFixtureDirectory.withDirectory { first in
            let firstFile = try first.fileURL(named: "sample.json")
            try marker.write(to: firstFile)
            let innerRoot = try SyntheticFixtureDirectory.withDirectory { second in
                #expect(second.root != first.root)
                #expect(second.root.deletingLastPathComponent() == first.root.deletingLastPathComponent())
                let otherFile = try second.fileURL(named: "sample.json")
                #expect(!FileManager.default.fileExists(atPath: otherFile.path))
                try Data([90]).write(to: otherFile)
                #expect(try Data(contentsOf: otherFile) == Data([90]))
                #expect(try Data(contentsOf: first.fileURL(named: "sample.json")) == marker)
                return second.root
            }
            #expect(!FileManager.default.fileExists(atPath: innerRoot.path))
            #expect(try Data(contentsOf: firstFile) == marker)
            return first.root
        }
        #expect(!FileManager.default.fileExists(atPath: outerRoot.path))
    }

    @Test("A generated file URL cannot name an ancestor, absolute path or nested component")
    func rejectsInvalidLeaves() throws {
        try SyntheticFixtureDirectory.withDirectory { fixture in
            for invalid in ["", ".", "..", "../outside", "subdir/file", "/absolute",
                            "subdir\\file", "nul\u{0000}name"] {
                #expect(throws: SyntheticFixtureDirectory.Failure.invalidLeaf) {
                    _ = try fixture.fileURL(named: invalid)
                }
            }
            let file = try fixture.fileURL(named: "friendly name.json")
            #expect(file.deletingLastPathComponent().path == fixture.root.path)
        }
    }

    @Test("Links to an independent synthetic fixture are never returned as owned files")
    func rejectsLinks() throws {
        try SyntheticFixtureDirectory.withDirectory { sibling in
            let marker = Data([9, 8, 7])
            let original = try sibling.fileURL(named: "sibling.dat")
            let missing = try sibling.fileURL(named: "missing.dat")
            try marker.write(to: original)
            try SyntheticFixtureDirectory.withDirectory { fixture in
                let alias = try fixture.fileURL(named: "alias.dat")
                let dangling = try fixture.fileURL(named: "dangling.dat")
                let hard = try fixture.fileURL(named: "hard.dat")
                try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
                try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: missing)
                try FileManager.default.linkItem(at: original, to: hard)
                for unsafe in ["alias.dat", "dangling.dat", "hard.dat"] {
                    #expect(throws: SyntheticFixtureDirectory.Failure.unsafeExistingFile) {
                        _ = try fixture.fileURL(named: unsafe)
                    }
                }
            }
            #expect(try Data(contentsOf: original) == marker)
            #expect(!FileManager.default.fileExists(atPath: missing.path))
        }
    }

    @Test("A failing body still releases its own synthetic directory")
    func cleanupAfterFailure() throws {
        var observed: URL?
        do {
            try SyntheticFixtureDirectory.withDirectory { fixture -> Void in
                observed = fixture.root
                try Data([5]).write(to: fixture.fileURL(named: "marker.dat"))
                throw DeliberateFailure.expected
            }
            Issue.record("Fixture did not propagate the original failure")
        } catch DeliberateFailure.expected {
            let root = try #require(observed)
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
    }

    @Test("Replacement of the fixture root is detected without deleting the replacement")
    func refusesReplacedRoot() throws {
        try SyntheticFixtureDirectory.withDirectory { enclosing in
            // Both the original and its replacement are generated exclusively by this test.
            let moved = enclosing.root.appendingPathComponent("moved", isDirectory: true)
            var replaced: URL?
            do {
                try SyntheticFixtureDirectory.withDirectory { fixture -> Void in
                    replaced = fixture.root
                    try FileManager.default.moveItem(at: fixture.root, to: moved)
                    try FileManager.default.createSymbolicLink(at: fixture.root, withDestinationURL: moved)
                    #expect(throws: SyntheticFixtureDirectory.Failure.rootChanged) {
                        _ = try fixture.fileURL(named: "must-not-write.dat")
                    }
                }
                Issue.record("Fixture accepted a replaced root")
            } catch SyntheticFixtureDirectory.Failure.rootChanged {
                // The helper correctly left both the target and replacement alone.
                let alias = try #require(replaced)
                #expect(FileManager.default.fileExists(atPath: moved.path))
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == moved.path)
                try FileManager.default.removeItem(at: alias) // The test itself created this link.
            }
        }
    }
}
