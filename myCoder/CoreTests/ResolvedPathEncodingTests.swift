import Foundation
import Testing
@testable import MyCoderCore

@Suite("UTF-8 paths returned by realpath")
struct ResolvedPathEncodingTests {
    @Test("Existing and missing path components preserve Unicode through a symbolic link")
    func unicodePaths() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("проект-🌱")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            do { try files.removeItem(at: root) }
            catch { Issue.record("Fixture cleanup failed: \(error)") }
        }
        let alias = root.appendingPathComponent("ссылка")
        try files.createSymbolicLink(at: alias, withDestinationURL: folder)
        // Foundation can preserve /var while Darwin canonicalizes it to /private/var.
        let pointer = try #require(realpath(root.path, nil))
        defer { free(pointer) }
        let canonical = String(cString: pointer) + "/проект-🌱"
        #expect(WebToolProtocolEmulator.resolvedPath(alias.path) == canonical)
        #expect(WebToolProtocolEmulator.resolvedPath(alias.path + "/ещё/文.txt") == canonical + "/ещё/文.txt")
    }
}
