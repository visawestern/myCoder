import Foundation
import Testing
@testable import MyCoderCore

@Suite("Log budget preserves whole UTF-8 records")
struct LogBudgetWholeTailTests {
    private static let budgetBytes: UInt64 = 28
    private static let appended = "fresh\n"

    @Test("Oversized terminal record contributes no partial UTF-8 bytes", arguments: ["\n", "x"])
    func discardsOversizedRecord(terminator: String) throws {
        let source = String(repeating: "🙂", count: 7) + terminator
        let read = try Self.readAfterAppending(to: source)
        #expect(read == Self.appended)
    }

    @Test("Protected log retains older whole records when the last cannot fit")
    func preservesEarlierWholeRecords() throws {
        // More than one backward read is needed to get past the final record.
        let oversized = String(repeating: "🙂", count: 17_500) + "\n"
        let older = "older one\nnewer two\n"
        let discarded = String(repeating: "Ж", count: 19) + "\n"
        let read = try Self.readAfterAppending(to: discarded + older + oversized)
        #expect(read == older + Self.appended)
    }

    @Test("A complete latest line survives both a cut and a boundary-aligned read",
          arguments: ["latest\n", "rrrrrrrrrrrrrrrrrrr\n"])
    func keepsNewestCompleteRecord(latest: String) throws {
        let oversized = String(repeating: "🙂", count: 13) + "\n"
        let read = try Self.readAfterAppending(to: oversized + latest)
        #expect(read == latest + Self.appended)
    }

    private static func readAfterAppending(to existingText: String) throws -> String? {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("whole-log-" + UUID().uuidString)
        let logs = root.appendingPathComponent("logs")
        try manager.createDirectory(at: logs, withIntermediateDirectories: true)
        let budget = LogBudget(root: logs, maxTotalBytes: budgetBytes)
        defer {
            LogFile.forgetProcessState(for: budget)
            try? manager.removeItem(at: root)
        }
        let log = logs.appendingPathComponent("protected.log")
        let outside = root.appendingPathComponent("outside.log")
        let outsideBytes = Data(repeating: 0x7A, count: 40)
        try Data(existingText.utf8).write(to: log)
        try outsideBytes.write(to: outside)
        try LogFile.appendThrowing(appended, to: log, maxBytes: 1_000_000, budget: budget)
        let result = try Data(contentsOf: log)
        let readOutside = try Data(contentsOf: outside)
        #expect(UInt64(result.count) <= budgetBytes)
        #expect(readOutside == outsideBytes)
        return String(data: result, encoding: .utf8)
    }
}
