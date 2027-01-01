import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Manual component benchmark only. One private immutable SQLite snapshot,
/// actual local message and display-part reads in eight worker tasks only.
/// No database/bridge singleton, application, network, model context, or rendering.
@Suite("Local history parallel read probe", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_SQL_READ_PROBE"] == "1"))
struct LocalHistoryParallelReadProbeTests {
    private enum ProbeError: Error {
        case unexpectedRowsOrParts
        case invalidChunkCount
    }

    /// Value-only projections cross worker boundaries. No Foundation/SQLite
    /// connection, statement, or unannotated database record is sent.
    private struct Part: Equatable, Sendable {
        let id: String
        let messageID: String
        let type: String
        let content: String?
        var toolName: String? = nil
        var toolArgs: String? = nil
        var toolCallID: String? = nil
        let sequenceOrder: Int
        var hasToolResult = false
        var toolResultLength = 0
    }

    private struct Record: Equatable, Sendable {
        let id: String
        let sessionID: String
        let role: String
        let body: String
        let createdAt: Date
        var reasoning: String? = nil
        let finished: Bool
        var modelID: String? = nil
        var providerID: String? = nil
        var promptTokens: Int? = nil
        var completionTokens: Int? = nil
        var costUSD: Double? = nil
        var metadata: String? = nil
        let parts: [Part]

        var visibleUTF8Bytes: Int {
            body.utf8.count + parts.reduce(0) { $0 + ($1.content?.utf8.count ?? 0) }
        }
    }

    private struct Chunk: Sendable {
        let index: Int
        let records: [Record]
    }

    private struct Fixture {
        let name: String
        let snapshot: URL
        let sessionID: String
        let start: Int
        let completeHistoryCount: Int
        let expected: [Record]
    }

    @Test("Measure eight independent readonly SQLite worker tasks over the same ten-turn tail")
    func matchedReadonlyReaders() async throws {
        try #require(TestRunDetector.isRunningTests)
        let root = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mycoder-sql-read-probe-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Unable to remove private benchmark directory: \(error)") }
        }

        // One typical light transcript and one deliberately long turn >60 rows.
        // Both measured tails are ten complete fixture turns plus an unfinished
        // one, not simply the last ten user rows or the last 60 messages.
        let cases = [(name: "compact", completed: 24, responseScalars: 512, longTurn: false),
                     (name: "long-turn", completed: 48, responseScalars: 4096, longTurn: true)]
        for config in cases {
            let fixture = try makeFixture(root: root, name: config.name, completed: config.completed,
                                          responseScalars: config.responseScalars, longTurn: config.longTurn)
            try await measure(fixture)
        }
    }

    private func measure(_ fixture: Fixture) async throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fixture.snapshot.path)
        let sizeNumber = try #require(attrs[.size] as? NSNumber)
        let size = sizeNumber.intValue
        try #require(size > 0 && size <= 64 * 1024 * 1024)
        let before = try Data(contentsOf: fixture.snapshot)
        let clock = ContinuousClock()
        let setupStart = clock.now
        var readers: [DatabaseManager] = []
        // Each manager belongs to this test and starts in memory; replace only
        // that private connection with a separate SQLite readonly connection.
        // There is no schema initialization on the file and no writer left.
        for _ in 0..<8 {
            readers.append(try makeReadonlyReader(snapshot: fixture.snapshot))
        }
        let handleIDs = readers.compactMap { $0.db }.map { ObjectIdentifier($0) }
        try #require(handleIDs.count == 8 && Set(handleIDs).count == 8)
        let setupMilliseconds = milliseconds(setupStart.duration(to: clock.now))

        // One unmeasured, single batched read is a correctness oracle only:
        // no timing, no ratio, and no single/2/4-worker comparison.
        let oracle = try Self.batchedRead(readers[0], sessionID: fixture.sessionID,
                                          offset: fixture.start, count: fixture.expected.count)
        try verify(oracle, expected: fixture.expected)
        // Warm the same eight disjoint reads once without timing. We do not
        // flush system file caches or claim cold-device timing.
        let warm = try await Self.readEight(readers: readers, sessionID: fixture.sessionID,
                                           offset: fixture.start, count: fixture.expected.count)
        try verify(warm, expected: oracle)

        let visibleBytes = fixture.expected.reduce(0) { $0 + $1.visibleUTF8Bytes }
        let partCount = fixture.expected.reduce(0) { $0 + $1.parts.count }
        print("P01_SQL_READ fixture=\(fixture.name) history_rows=\(fixture.completeHistoryCount) " +
              "tail_rows=\(fixture.expected.count) parts=\(partCount) " +
              "visible_utf8_bytes=\(visibleBytes) snapshot_bytes=\(size) " +
              "private_setup_ms=\(setupMilliseconds) logical_cpu=\(ProcessInfo.processInfo.activeProcessorCount)")

        // Only the eight-task read is measured. Timing includes retrieval,
        // projection, task scheduling and ordered merge, not assertion/setup.
        var samples: [Double] = []
        for round in 1...5 {
            let started = clock.now
            let actual = try await Self.readEight(readers: readers, sessionID: fixture.sessionID,
                                                 offset: fixture.start, count: fixture.expected.count)
            let elapsed = milliseconds(started.duration(to: clock.now))
            try verify(actual, expected: oracle)
            samples.append(elapsed)
            print("P01_SQL_READ fixture=\(fixture.name) round=\(round) workers=8 read_merge_ms=\(elapsed)")
        }
        let ordered = samples.sorted()
        try #require(ordered.count == 5)
        print("P01_SQL_READ_MEDIAN fixture=\(fixture.name) workers=8 samples=\(ordered.count) " +
              "median_ms=\(ordered[ordered.count / 2])")

        // No mutable source file was used and no writes happened to this
        // snapshot. This comparison is outside all measured operations.
        let after = try Data(contentsOf: fixture.snapshot)
        let unchanged = before == after
        try #require(unchanged)
    }

    private func makeReadonlyReader(snapshot: URL) throws -> DatabaseManager {
        let reader = DatabaseManager.createInMemory()
        let inMemory = reader.isInMemory && reader.dbPath == ":memory:"
        try #require(inMemory)
        _ = try #require(reader.startupReadReceipt)
        let connection = try Connection(snapshot.path, readonly: true)
        try #require(connection.readonly)
        reader.db = connection
        let assigned = try #require(reader.db)
        try #require(assigned === connection && assigned.readonly)
        return reader
    }

    private static func readEight(readers: [DatabaseManager], sessionID: String,
                                  offset: Int, count: Int) async throws -> [Record] {
        let workers = 8
        guard count >= workers, readers.count == workers else { throw ProbeError.invalidChunkCount }
        return try await withThrowingTaskGroup(of: Chunk.self) { group in
            for index in 0..<workers {
                let reader = readers[index]
                // Disjoint contiguous row ranges; merge cannot skip a row
                // or reorder same-second messages by ID.
                let start = count * index / workers
                let end = count * (index + 1) / workers
                group.addTask {
                    let rows = try Self.batchedRead(reader, sessionID: sessionID,
                                                    offset: offset + start, count: end - start)
                    return Chunk(index: index, records: rows)
                }
            }

            var chunks: [Chunk] = []
            for try await chunk in group { chunks.append(chunk) }
            guard chunks.count == workers else { throw ProbeError.invalidChunkCount }
            return chunks.sorted { $0.index < $1.index }.flatMap { $0.records }
        }
    }

    private static func batchedRead(_ reader: DatabaseManager, sessionID: String,
                                    offset: Int, count: Int) throws -> [Record] {
        let rows = try reader.getMessagesBySession(sessionId: sessionID, limit: count, offset: offset)
        return try projected(reader, rows: rows, expectedCount: count, sessionID: sessionID)
    }

    /// Same read and passive display projection in the oracle and each worker, with all
    /// returned fields captured for exact independent fixture comparison.
    private static func projected(_ reader: DatabaseManager, rows: [MessageRecord],
                                  expectedCount: Int, sessionID: String) throws -> [Record] {
        let ids = rows.map(\.id)
        let unique = Set(ids)
        guard rows.count == expectedCount, unique.count == ids.count,
              rows.allSatisfy({ $0.sessionId == sessionID }) else {
            throw ProbeError.unexpectedRowsOrParts
        }
        let parts = try reader.getMessagePartsForHistoryDisplay(messageIds: ids)
        guard Set(parts.keys) == unique else { throw ProbeError.unexpectedRowsOrParts }
        return try rows.map { row in
            guard let raw = parts[row.id] else { throw ProbeError.unexpectedRowsOrParts }
            let projectedParts = raw.map { part in
                Part(id: part.id, messageID: part.messageId, type: part.type, content: part.content,
                     toolName: part.toolName, toolArgs: part.toolArgs, toolCallID: part.toolCallId,
                     sequenceOrder: part.sequenceOrder, hasToolResult: part.hasToolResult,
                     toolResultLength: part.toolResultLength)
            }
            return Record(id: row.id, sessionID: row.sessionId, role: row.role, body: row.content,
                          createdAt: row.createdAt, reasoning: row.reasoning, finished: row.isFinished,
                          modelID: row.modelId, providerID: row.providerId, promptTokens: row.promptTokens,
                          completionTokens: row.completionTokens, costUSD: row.costUsd, metadata: row.metadata,
                          parts: projectedParts)
        }
    }

    /// Use a Boolean receipt to avoid printing large synthetic bodies on an
    /// assertion failure. The equality includes all fields and ordered parts.
    private func verify(_ actual: [Record], expected: [Record]) throws {
        let same = actual == expected
        try #require(same, "All row/part fields and original order must equal independently seeded fixture")
    }

    private func makeFixture(root: URL, name: String, completed: Int,
                             responseScalars: Int, longTurn: Bool) throws -> Fixture {
        let sessionID = "\(name)-chat"
        let foreign = "\(name)-foreign-chat"
        let database = DatabaseManager.createInMemory()
        let inMemory = database.isInMemory && database.dbPath == ":memory:"
        try #require(inMemory)
        _ = try #require(database.startupReadReceipt)
        let groups = fixtureGroups(sessionID: sessionID, completed: completed,
                                   responseScalars: responseScalars, longTurn: longTurn)
        let all = groups.flatMap { $0 }
        let expected = groups.suffix(11).flatMap { $0 }
        try #require(expected.count >= 8)
        if longTurn { try #require(groups[completed - 1].count > 60) }

        try database.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try database.insertSession(id: sessionID, projectId: "fixture", title: "Fixture", directory: root.path)
        try database.insertSession(id: foreign, projectId: "fixture", title: "Foreign", directory: root.path)
        // Opaque synthetic text representing a deferred image payload; never
        // interpreted or decoded in the probe.
        let hidden = String(repeating: "f", count: 16_384)
        try database.inTransaction {
            for (index, rows) in groups.enumerated() {
                try database.insertMessage(id: "foreign-\(index)", sessionId: foreign,
                                           role: "user", content: "Unrelated synthetic row")
                for row in rows {
                    try database.insertMessage(id: row.id, sessionId: sessionID, role: row.role,
                                               content: row.body, modelId: row.modelID,
                                               providerId: row.providerID, reasoning: row.reasoning,
                                               metadata: row.metadata, isFinished: row.finished)
                    for part in row.parts {
                        try database.insertMessagePart(id: part.id, messageId: row.id, type: part.type,
                                                       content: part.type == "image" ? hidden : part.content,
                                                       sequenceOrder: part.sequenceOrder)
                    }
                }
            }
        }
        let source = try #require(database.db)
        try source.execute("UPDATE messages SET created_at = 42")
        let expectedFirst = try #require(expected.first)
        let expectedLast = try #require(expected.last)
        let startValue = try database.messagePosition(sessionId: sessionID, messageID: expectedFirst.id)
        let endValue = try database.messagePosition(sessionId: sessionID, messageID: expectedLast.id)
        let start = try #require(startValue)
        let end = try #require(endValue)
        try #require(start == all.count - expected.count && end == all.count - 1)
        // SQLite backup copies the committed database, including rowids. All
        // writes and this writer connection stay within fixture construction.
        let snapshot = root.appendingPathComponent("\(name).sqlite")
        try saveSnapshot(source: source, to: snapshot)
        return Fixture(name: name, snapshot: snapshot, sessionID: sessionID, start: start,
                       completeHistoryCount: all.count, expected: expected)
    }

    private func saveSnapshot(source: Connection, to url: URL) throws {
        let destination = try Connection(url.path)
        let backup = try source.backup(usingConnection: destination)
        try backup.step()
        backup.finish()
    }

    /// Complete/incomplete turns here are fixture facts, not a new completion
    /// inference in production. Reverse lexical IDs and identical timestamps
    /// make tie ordering observable; latest 11 groups mean 10 complete + 1 active.
    private func fixtureGroups(sessionID: String, completed: Int, responseScalars: Int,
                               longTurn: Bool) -> [[Record]] {
        var groups: [[Record]] = []
        for n in 1...(completed + 1) {
            let id = "u\(1_000 - n)"
            let active = n > completed
            let replyCount = active ? 1 : (longTurn && n == completed ? 65 : (n % 3) + 1)
            var rows = [fixtureRow(id: id, sessionID: sessionID, role: "user",
                                   count: 24, finished: true, deferred: false)]
            for reply in 0..<replyCount {
                rows.append(fixtureRow(id: "\(id)-reply-\(reply)", sessionID: sessionID, role: "assistant",
                                       count: responseScalars, finished: !active, deferred: reply % 4 == 0))
            }
            groups.append(rows)
        }
        return groups
    }

    private func fixtureRow(id: String, sessionID: String, role: String,
                            count: Int, finished: Bool, deferred: Bool) -> Record {
        let body = "Fictional \(id) " + String(repeating: "字α abc ", count: count)
        var parts = [Part(id: "\(id)-text", messageID: id, type: "text",
                          content: body, sequenceOrder: 0)]
        if deferred {
            parts.append(Part(id: "\(id)-image", messageID: id, type: "image",
                              content: nil, sequenceOrder: 1))
        }
        return Record(id: id, sessionID: sessionID, role: role, body: body,
                      createdAt: Date(timeIntervalSince1970: 42), finished: finished, parts: parts)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }
}
