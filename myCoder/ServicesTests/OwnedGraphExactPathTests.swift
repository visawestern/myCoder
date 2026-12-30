import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

@Suite("Owned graph exact path safety")
struct OwnedGraphExactPathTests {
    @Test("Nested symbolic links and traversal are excluded without reading their target")
    func confinedPathWalk() throws {
        let scratch = try TestDatabaseScratch.directory("graph-parent-links")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let root = scratch.appendingPathComponent("Project")
        let external = scratch.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let inside = Data("func insideAnchor() {}".utf8)
        let outside = Data("func unrelatedExternalAnchor() {}".utf8)
        try inside.write(to: root.appendingPathComponent("Sources/Inside.swift"))
        try outside.write(to: external.appendingPathComponent("Outside.swift"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Escape"), withDestinationURL: external)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Alias.swift"),
                                                    withDestinationURL: external.appendingPathComponent("Outside.swift"))
        let records = [
            indexRecord(path: "Sources/Inside.swift", bytes: inside),
            indexRecord(path: "Escape/Outside.swift", bytes: outside),
            indexRecord(path: "Alias.swift", bytes: outside),
            indexRecord(path: "../External/Outside.swift", bytes: outside),
            indexRecord(path: external.appendingPathComponent("Outside.swift").path, bytes: outside)
        ]
        let reconciled = OwnedPointGraphFiles.reconciled(records, projectPath: root.path)
        #expect(reconciled.map(\.path) == ["Sources/Inside.swift"])
        #expect(reconciled.first?.searchableText == "func insideAnchor() {}")
        #expect(OwnedPointGraphFiles.reconciled(records, projectPath: root.path).map(\.path) == ["Sources/Inside.swift"])
    }

    @Test("Canonically equal Unicode aliases and collapsed SQL keys cannot satisfy an exact graph receipt")
    func exactBytesRejectUnicodeAlias() throws {
        let scratch = try TestDatabaseScratch.directory("graph-unicode-rows")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let file = scratch.appendingPathComponent("graph.sqlite")
        let connection = try Connection(file.path)
        let store = CodeIndexStore(db: connection, tablePrefix: "synthetic_exact")
        try store.createSchemaUnlocked()
        let nfc = "Caf\u{00E9}.swift"
        let nfd = "Cafe\u{0301}.swift"
        #expect(nfc == nfd)
        #expect(Data(nfc.utf8) != Data(nfd.utf8))
        let code = Data("func anchor() {}".utf8)
        let record = indexRecord(path: nfc, bytes: code)
        let other = CodeIndexExtractor.extract(path: nfd, text: "func anchor() {}", language: "swift")
        try store.write(other, hash: record.hash, size: record.size, mtime: record.lastModified)
        #expect(try CodeIndexService.searchExisting(store: store, records: [record],
                                                   query: "anchor", focusQuery: "", limit: 8) == nil)
        let exact = CodeIndexExtractor.extract(path: nfc, text: "func anchor() {}", language: "swift")
        try store.write(exact, hash: record.hash, size: record.size, mtime: record.lastModified)
        #expect(try store.counts().files == 2)
        #expect(try CodeIndexService.searchExisting(store: store, records: [record],
                                                   query: "anchor", focusQuery: "", limit: 8) == nil)
        try store.remove(paths: [nfd])
        let observed = try CodeIndexService.searchExisting(store: store, records: [record],
                                                           query: "anchor", focusQuery: "", limit: 8)
        let matches = try #require(observed)
        #expect(matches.first.map { Data($0.symbol.path.utf8) } == Data(nfc.utf8))
    }

    private func indexRecord(path: String, bytes: Data) -> FileIndexRecord {
        FileIndexRecord(path: path, hash: ProjectFileScanner.hash(of: bytes), size: bytes.count,
                        lastModified: 0, language: "swift", searchableText: String(decoding: bytes, as: UTF8.self))
    }
}
