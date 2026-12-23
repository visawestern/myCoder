import Foundation
import Testing
@testable import MyCoderCore

@Suite("Reported file path labels")
struct ReportedFilePathLabelsTests {
    @Test("Same basename in two project-relative rows displays both relative paths")
    func distinctRelativePaths() {
        let paths = ["Sources/Config.swift", "Tests/Config.swift", "docs/README.md"]
        let labels = ReportedFilePathLabels.labels(for: paths)
        #expect(labels[paths[0]] == "Sources/Config.swift")
        #expect(labels[paths[1]] == "Tests/Config.swift")
        #expect(labels[paths[2]] == "README.md")
        #expect(Set(labels.values).count == paths.count)
        #expect(ReportedFilePathLabels.labels(for: paths.reversed().map { $0 }) == labels)
    }

    @Test("Unrelated absolute paths are distinguished without showing private parents")
    func unknownAbsoluteRoots() {
        let paths = ["/Users/FictionalAlice/hidden/Config.swift",
                     "/Users/FictionalBob/hidden/Config.swift",
                     "Config.swift · #1"]
        let labels = ReportedFilePathLabels.labels(for: paths)
        #expect(labels[paths[0]] == "Config.swift · #2")
        #expect(labels[paths[1]] == "Config.swift · #3")
        #expect(labels[paths[2]] == "Config.swift · #1")
        #expect(Set(labels.values).count == paths.count)
        #expect(labels.values.allSatisfy { !$0.contains("/") && !$0.contains("Fictional") })
    }

    @Test("Artifact labels preserve safe project-relative names, not absolute or traversal prefixes")
    func scopedArtifactLabels() {
        let root = "/Users/Fictional/Work"
        let paths = [root + "/Sources/Config.swift", root + "/Tests/Config.swift",
                     root + "/../Outside/private.txt", root + "Other/secret.txt",
                     "docs/README.md", "~/private/note.txt", "C:\\Private\\memo.txt",
                     "./~/hidden/dot.txt", "file:///Users/Fictional/remote/report.txt"]
        let labels = ReportedFilePathLabels.labels(
            for: paths, projectRoot: root, preferRelativePaths: true)
        #expect(labels[paths[0]] == "Sources/Config.swift")
        #expect(labels[paths[1]] == "Tests/Config.swift")
        #expect(labels[paths[2]] == "private.txt")
        #expect(labels[paths[3]] == "secret.txt")
        #expect(labels[paths[4]] == "docs/README.md")
        #expect(labels[paths[5]] == "note.txt")
        #expect(labels[paths[6]] == "memo.txt")
        #expect(labels[paths[7]] == "dot.txt")
        #expect(labels[paths[8]] == "report.txt")
        #expect(labels.values.allSatisfy { !$0.contains("Fictional") && !$0.hasPrefix("/") })
        #expect(Set(labels.values).count == paths.count)
    }

    @Test("Ambiguous whitespace and controls never expose private parent components", arguments: [false, true])
    func ambiguousExternalPaths(preferRelativePaths: Bool) {
        let paths = [
            " /Users/FictionalAlice/private/Config.swift",
            "\t/Users/FictionalBob/private/Config.swift",
            "/Users/FictionalCarol/private/Config.swift ",
            "\u{0007}/Users/FictionalDave/private/Config.swift",
            "./ /Users/FictionalEve/private/Config.swift",
            "\u{200B}/Users/FictionalFinn/private/Config.swift",
            "/Users/FictionalGail/private/Co\u{202E}nfig.swift",
            "src/Config.swift", "Config.swift · #1", "…",
            "docs/Folder Name/Read me.txt",
            "/\u{0301}Users/FictionalHal/private/Config.swift",
            "/Users/FictionalIra/private/\u{0301}Config.swift",
            "file:\u{0301}///Users/FictionalJo/private/Config.swift",
            "\"/Users/FictionalKai/private/Config.swift\"",
            "'/Users/FictionalLiu/private/Config.swift",
            "/Users/FictionalMo/private/Config.swift'",
            "\u{0060}/Users/FictionalNoa/private/Config.swift\u{0060}",
            "“/Users/FictionalOli/private/Config.swift”",
            "./'/Users/FictionalPia/private/Config.swift",
            "./\u{2E02}/Users/FictionalQuin/private/Config.swift"
        ]
        let labels = ReportedFilePathLabels.labels(for: paths, preferRelativePaths: preferRelativePaths)
        for path in paths.prefix(6) {
            #expect(labels[path]?.hasPrefix("Config.swift · #") == true)
            #expect(labels[path] != "Config.swift · #1")
        }
        #expect(labels[paths[6]]?.hasPrefix("… · #") == true)
        #expect(labels[paths[7]] == "src/Config.swift")
        #expect(labels[paths[8]] == "Config.swift · #1")
        #expect(labels[paths[10]] == (preferRelativePaths ? "docs/Folder Name/Read me.txt" : "Read me.txt"))
        #expect(labels[paths[11]]?.hasPrefix("Config.swift · #") == true)
        #expect(labels[paths[12]]?.hasPrefix("… · #") == true)
        #expect(labels[paths[13]]?.hasPrefix("Config.swift · #") == true)
        for quotedPath in paths.suffix(7) {
            #expect(labels[quotedPath]?.hasPrefix("Config.swift · #") == true)
            #expect(labels[quotedPath] != "Config.swift · #1")
        }
        #expect(labels.values.allSatisfy { !$0.contains("Fictional") && !$0.contains("private") })
        #expect(labels.values.allSatisfy { label in
            !label.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
            }
        })
        #expect(Set(labels.values).count == paths.count)
        #expect(ReportedFilePathLabels.labels(
            for: Array(paths.reversed()), preferRelativePaths: preferRelativePaths) == labels)
    }
}
