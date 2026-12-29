import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServicesExecution

@Suite("Owned template descriptor reads", .serialized)
struct OwnedCommandTemplateReaderTests {
    @Test("Exact UTF-8 bytes survive; invalid or over-budget input is rejected")
    func exactBoundedUTF8() throws {
        try #require(TestRunDetector.isRunningTests)
        let home = try fixtureHome()
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        let file = CommandFileManager.fileURL(name: "fixture", homeDirectory: home)
        let text = "---\nname: fixture\n---\n  exact é\n\tline  "
        try Data(text.utf8).write(to: file)
        let read = try #require(OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home))
        #expect(read.utf8.elementsEqual(text.utf8))
        try Data([0xff]).write(to: file)
        #expect(OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home) == nil)
        try Data(repeating: 0x41, count: OwnedCommandTemplateReader.maximumBytes + 1).write(to: file)
        #expect(OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home) == nil)
    }

    @Test("A deterministic replacement after metadata observation cannot be read as the original file")
    func replacementBetweenObservationAndOpen() throws {
        try #require(TestRunDetector.isRunningTests)
        let home = try fixtureHome()
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        let file = CommandFileManager.fileURL(name: "fixture", homeDirectory: home)
        let outside = home.appendingPathComponent("synthetic-unrelated.txt")
        let original = Data("original synthetic bytes".utf8)
        let foreign = Data("other___ synthetic bytes".utf8)
        try original.write(to: file)
        try foreign.write(to: outside)
        var observed = false
        let symbolic = OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home, afterObservation: {
            observed = true
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        })
        #expect(observed && symbolic == nil)
        #expect(try Data(contentsOf: outside) == foreign)
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        let replacement = home.appendingPathComponent("synthetic-replacement.txt")
        try foreign.write(to: replacement)
        observed = false
        let regular = OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home, afterObservation: {
            observed = true
            // Keep the original inode allocated so the replacement cannot reuse it.
            try FileManager.default.moveItem(at: file, to: home.appendingPathComponent("retired-original.txt"))
            try FileManager.default.moveItem(at: replacement, to: file)
        })
        #expect(observed && regular == nil)
        #expect(try Data(contentsOf: file) == foreign)
    }

    @Test("Replacing the command directory during a read cannot redirect the descriptor")
    func retiredDirectoryCannotReturnData() throws {
        try #require(TestRunDetector.isRunningTests)
        let home = try fixtureHome()
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        let directory = CommandFileManager.commandsDirectory(homeDirectory: home)
        let file = CommandFileManager.fileURL(name: "fixture", homeDirectory: home)
        try Data("own synthetic file".utf8).write(to: file)
        let alternate = home.appendingPathComponent("unrelated-directory")
        try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: false)
        try Data("other synthetic file".utf8).write(to: alternate.appendingPathComponent("fixture.md"))
        var observed = false
        let text = OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home, afterObservation: {
            observed = true
            try FileManager.default.moveItem(at: directory, to: home.appendingPathComponent("retired-directory"))
            try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: alternate)
        })
        #expect(observed && text == nil)
        #expect(OwnedCommandTemplateReader.read(name: "fixture", homeDirectory: home) == nil)
    }

    private func fixtureHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-owned-template-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: CommandFileManager.commandsDirectory(homeDirectory: home), withIntermediateDirectories: true)
        return home
    }
}
