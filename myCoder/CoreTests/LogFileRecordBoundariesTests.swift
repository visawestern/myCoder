import Foundation
import Testing
@testable import MyCoderCore

@Suite("Per-file log limits preserve UTF-8 line boundaries")
struct LogFileRecordBoundariesTests {
    @Test("Rotation normalizes oversized current logs and legacy archives at whole records")
    func rotationKeepsOnlyWholeRecords() throws {
        let root = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("console.log")
        let priorArchive = log.appendingPathExtension("1")
        let oversized = String(repeating: "🙂", count: 8) + "\nok\n"
        try Data(oversized.utf8).write(to: log)
        try Data(oversized.utf8).write(to: priorArchive)

        try LogFile.appendThrowing("new\n", to: log, maxBytes: 7, archiveCount: 2)

        #expect(try String(contentsOf: log, encoding: .utf8) == "new\n")
        #expect(try String(contentsOf: priorArchive, encoding: .utf8) == "ok\n")
        #expect(try String(contentsOf: log.appendingPathExtension("2"), encoding: .utf8) == "ok\n")
    }

    @Test("The next entry does not join a truncated emoji line", arguments: ["\n", "\r\n"])
    func clippingPreservesNewline(ending: String) throws {
        let root = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("stream.log")

        let limit: UInt64 = ending.utf8.count == 1 ? 10 : 11
        try LogFile.appendThrowing("🙂🙂🙂" + ending, to: log, maxBytes: limit)
        try LogFile.appendThrowing("x\n", to: log, maxBytes: limit)

        let bytes = try Data(contentsOf: log)
        #expect(bytes.count <= limit)
        #expect(String(data: bytes, encoding: .utf8) == "🙂…" + ending + "x\n")
        #expect(!FileManager.default.fileExists(atPath: log.appendingPathExtension("1").path))
    }

    @Test("Clipping an unterminated payload does not invent a newline")
    func clippingWithoutTerminator() throws {
        let root = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("fragment.log")
        try LogFile.appendThrowing("abcdef", to: log, maxBytes: 5)
        #expect(try String(contentsOf: log, encoding: .utf8) == "ab…")
    }

    @Test("Even very small file caps never expand an oversized record", arguments: [0, 1, 2])
    func tinyLimitsAreRespected(limit: Int) throws {
        let root = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("audit.log")
        try LogFile.appendThrowing("🙂 oversized\n", to: log, maxBytes: UInt64(limit))

        if limit == 0 {
            #expect(!FileManager.default.fileExists(atPath: log.path))
        } else {
            let bytes = try Data(contentsOf: log)
            #expect(bytes.count <= limit)
            #expect(bytes.last == 0x0A)
            #expect(String(data: bytes, encoding: .utf8) != nil)
        }
    }

    private static func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("log-boundary-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
