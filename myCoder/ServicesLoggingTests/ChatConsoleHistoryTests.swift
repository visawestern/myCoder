import Foundation
import Testing

@testable import MyCoderCore
@testable import MyCoderServicesLogging

/// Книга, п. 7.2: после перезапуска консоль чата показывает хвост файла
/// `~/.mycoder/logs/chats/<id>.log` (последние 2 000 строк), читая только
/// конец файла, с меткой «до перезапуска» и без дублей строк текущего запуска.
@MainActor
@Suite("Консоль чата: история прошлых запусков")
struct ChatConsoleHistoryTests {

    /// - Input: none. - Output: новая пустая временная папка.
    /// - What: у каждого теста своя папка логов. - Dependencies: FileManager.
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("console-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// - Input: папка, имя файла, строки, перевод строки в конце.
    /// - Output: URL записанного файла.
    /// - What: пишет строки через `\n`. - Dependencies: Foundation.
    @discardableResult
    private func write(_ lines: [String], to dir: URL, name: String = "big.log",
                       trailingNewline: Bool = true) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let text = lines.joined(separator: "\n") + (trailingNewline && !lines.isEmpty ? "\n" : "")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("большой файл: ровно последние N строк, прочитан только хвост")
    func bigFileTail() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Пишем блоками по 64 КиБ, чтобы сам тест держал в памяти только хвост.
        let lines = (0..<2_001).map { "14.12 13:24:05.123 → request #\($0) model=qwen" }
        let url = try write([], to: dir)
        let file = try FileHandle(forWritingTo: url)
        let block = Data(String(repeating: String(repeating: "x", count: 63) + "\n", count: 1024).utf8)
        for _ in 0..<(50 * 16) { try file.write(contentsOf: block) }
        try file.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try file.close()
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber).uint64Value
        #expect(size > 50 * 1024 * 1024, "файл действительно большой: \(size)")

        let tail = try LogTail.read(url, maxLines: 2_000)
        #expect(tail.lines == Array(lines.suffix(2_000)))
        #expect(tail.bytesRead < 512 * 1024, "прочитано \(tail.bytesRead) байт из \(size)")
    }

    @Test("крошечная порция, нет \\n в конце, строк меньше N, N = 0, пустой файл")
    func tailEdgeCases() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lines = (1...50).map { "line \($0)" }
        let url = try write(lines, to: dir, name: "a.log")
        #expect(try LogTail.read(url, maxLines: 7, chunkSize: 3).lines == Array(lines.suffix(7)))
        #expect(try LogTail.read(url, maxLines: 500).lines == lines)
        #expect(try LogTail.read(url, maxLines: 0).lines.isEmpty)

        let noNewline = try write(lines, to: dir, name: "b.log", trailingNewline: false)
        #expect(try LogTail.read(noNewline, maxLines: 3, chunkSize: 4).lines == ["line 48", "line 49", "line 50"])

        let empty = try write([], to: dir, name: "c.log")
        #expect(try LogTail.read(empty, maxLines: 10).lines.isEmpty)
    }

    @Test("кириллица, разрезанная границей порции, не портится")
    func multibyteAcrossChunks() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lines = ["⚠︎ Ошибка запроса: HTTP 429", "← ответ получен", "✓ write_file → 20 B"]
        let url = try write(lines, to: dir)
        for chunk in 1...9 {
            #expect(try LogTail.read(url, maxLines: 2, chunkSize: chunk).lines == Array(lines.suffix(2)))
        }
    }

    @Test("архив .1 читается, только если в текущем файле не хватило строк")
    func archiveOnlyWhenNeeded() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let current = try write(["c1", "c2", "c3"], to: dir, name: "s.log")
        try write(["a1", "a2", "a3", "a4", "a5"], to: dir, name: "s.log.1")
        let both = try LogTail.read(files: [current, current.appendingPathExtension("1")], maxLines: 6)
        #expect(both.lines == ["a3", "a4", "a5", "c1", "c2", "c3"])
        let onlyCurrent = try LogTail.read(files: [current, current.appendingPathExtension("1")], maxLines: 2)
        #expect(onlyCurrent.lines == ["c2", "c3"])
        #expect(onlyCurrent.bytesRead == 9, "архив не трогали")
        let missing = dir.appendingPathComponent("none.log")
        #expect(try LogTail.read(files: [missing, missing.appendingPathExtension("1")], maxLines: 5).lines.isEmpty)
    }

    @Test("перезапуск: строки прошлого запуска видны с пометкой, строки текущего не дублируются")
    func restartShowsPreviousRun() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let previousRun = ChatConsoleFileSink(directory: dir)
        let start = Date()
        await previousRun.append(sessionID: "chat-1", line: "→ request #1", date: start)
        await previousRun.append(sessionID: "chat-1", line: "← reply #1", date: start.addingTimeInterval(1))
        await previousRun.append(sessionID: "chat-1", line: "✗ turn failed", date: start.addingTimeInterval(2))

        // «Перезапуск»: новый экземпляр файла и пустая память консоли.
        let thisRun = ChatConsoleFileSink(directory: dir)
        let store = GenerationLogStore()
        await thisRun.append(sessionID: "chat-1", line: "→ request #2", date: start.addingTimeInterval(3))
        store.log(sessionID: "chat-1", "→ request #2")

        await ChatConsoleHistory.loadPreviousRun(sessionID: "chat-1", store: store, sink: thisRun,
                                                 maxLines: ChatConsoleHistory.maxLines, now: Date())
        let entries = store.entries(sessionID: "chat-1")
        #expect(entries.map(\.text) == ["→ request #1", "← reply #1", "✗ turn failed", "→ request #2"])
        #expect(entries.map(\.fromPreviousRun) == [true, true, true, false])
        #expect(abs(entries[1].date.timeIntervalSince(start.addingTimeInterval(1))) < 0.01, "время из штампа")

        // Повторное открытие чата файл не перечитывает.
        await ChatConsoleHistory.loadPreviousRun(sessionID: "chat-1", store: store, sink: thisRun,
                                                 maxLines: ChatConsoleHistory.maxLines, now: Date())
        #expect(store.entries(sessionID: "chat-1").count == 4)
    }

    @Test("история берёт ровно N последних строк прошлых запусков, в том числе из архива после ротации")
    func previousRunLimitAndRotation() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let previousRun = ChatConsoleFileSink(directory: dir, maxBytes: 200, archiveCount: 4)
        for index in 0..<12 {
            await previousRun.append(sessionID: "chat-2", line: "old \(index)", date: Date())
        }
        let url = try #require(previousRun.logURL(sessionID: "chat-2"))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path), "была ротация")

        let thisRun = ChatConsoleFileSink(directory: dir, maxBytes: 200, archiveCount: 4)
        for index in 0..<3 {
            await thisRun.append(sessionID: "chat-2", line: "new \(index)", date: Date())
        }
        let tail = try await thisRun.previousRunLines(sessionID: "chat-2", maxLines: 5)
        let texts = ChatConsoleHistory.entries(fromLines: tail.lines, now: Date()).map(\.text)
        #expect(texts == ["old 7", "old 8", "old 9", "old 10", "old 11"])
    }

    @Test("Ротация больше одного архива: видны старые строки каждого чата, а не живые")
    func priorRowsAcrossArchiveRing() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let a = "archive-chat-a"
        let b = "archive-chat-b"
        let bytesPerRow = "\(GenerationLogLogic.stamp(date)) a old 0\n".utf8.count
        let fileLimit = UInt64(bytesPerRow * 2)
        let first = ChatConsoleFileSink(directory: dir, maxBytes: fileLimit, archiveCount: 4)
        for index in 0..<8 {
            await first.append(sessionID: a, line: "a old \(index)", date: date)
            await first.append(sessionID: b, line: "b old \(index)", date: date)
        }

        let second = ChatConsoleFileSink(directory: dir, maxBytes: fileLimit, archiveCount: 4)
        for index in 0..<4 {
            await second.append(sessionID: a, line: "a new \(index)", date: date)
        }
        await second.append(sessionID: b, line: "b new 0", date: date)
        await second.append(sessionID: b, line: "b new 1", date: date)
        let url = try #require(second.logURL(sessionID: a))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("4").path))

        let visibleA = try await second.previousRunLines(sessionID: a, maxLines: 5)
        let visibleB = try await second.previousRunLines(sessionID: b, maxLines: 5)
        let oldA = ChatConsoleHistory.entries(fromLines: visibleA.lines, now: date)
        let oldB = ChatConsoleHistory.entries(fromLines: visibleB.lines, now: date)
        #expect(oldA.map(\.text) == (3..<8).map { "a old \($0)" })
        #expect(oldB.map(\.text) == (3..<8).map { "b old \($0)" })
        #expect(oldA.allSatisfy(\.fromPreviousRun) && oldB.allSatisfy(\.fromPreviousRun))
        #expect(visibleA.bytesRead <= fileLimit * 5)

        let third = ChatConsoleFileSink(directory: dir, maxBytes: fileLimit, archiveCount: 4)
        let reopened = try await third.previousRunLines(sessionID: a, maxLines: 5)
        let expected = ["a old 7", "a new 0", "a new 1", "a new 2", "a new 3"]
        #expect(ChatConsoleHistory.entries(fromLines: reopened.lines, now: date).map(\.text) == expected)
    }

    @Test("Режим без архивов не открывает оставшийся от старой конфигурации .1")
    func disabledArchiveRingIgnoresStaleArchive() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let current = try write(["current from previous run"], to: dir, name: "no-archive.log")
        try write(["stale archive"], to: dir, name: "no-archive.log.1")
        let sink = ChatConsoleFileSink(directory: dir, archiveCount: 0)
        #expect(sink.logURL(sessionID: "no-archive") == current)
        let tail = try await sink.previousRunLines(sessionID: "no-archive", maxLines: 8)
        #expect(tail.lines == ["current from previous run"])
    }

    @Test("«Сброс» после загрузки: история не возвращается при повторном открытии")
    func clearKeepsHistoryAway() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = ChatConsoleFileSink(directory: dir)
        await sink.append(sessionID: "chat-3", line: "→ request", date: Date())
        let store = GenerationLogStore()
        let fresh = ChatConsoleFileSink(directory: dir)
        await ChatConsoleHistory.loadPreviousRun(sessionID: "chat-3", store: store, sink: fresh, maxLines: 10, now: Date())
        #expect(store.entries(sessionID: "chat-3").count == 1)
        store.clear(sessionID: "chat-3")
        await ChatConsoleHistory.loadPreviousRun(sessionID: "chat-3", store: store, sink: fresh, maxLines: 10, now: Date())
        #expect(store.entries(sessionID: "chat-3").isEmpty)
        await ChatConsoleHistory.loadPreviousRun(sessionID: "", store: store, sink: fresh, maxLines: 10, now: Date())
        #expect(store.entriesBySession[""] == nil)
    }

    @Test("Отменённое открытие консоли не читает журнал и не лишает повторное открытие истории")
    func abandonedOpeningDoesNotConsumeHistory() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = "synthetic-a"
        let b = "synthetic-b"
        try write(["old A"], to: directory, name: "\(a).log")
        try write(["old B"], to: directory, name: "\(b).log")
        let console = ChatConsole(store: GenerationLogStore(), fileSink: ChatConsoleFileSink(directory: directory))
        console.store.log(sessionID: a, "A live")

        // The SwiftUI .task can be cancelled before its actor hop is serviced
        // when Projects replaces Console. Keep the test independent of wall time.
        let abandoned = Task { @MainActor in
            await console.loadPreviousRun(sessionID: a)
        }
        abandoned.cancel()
        await abandoned.value

        #expect(console.store.entries(sessionID: a).map(\.text) == ["A live"])
        await console.loadPreviousRun(sessionID: b)
        #expect(console.store.entries(sessionID: b).map(\.text) == ["old B"])

        // A real reopen must still read (not reuse a snapshot from the
        // abandoned task); repeat it to verify the existing deduplication.
        try write(["updated A"], to: directory, name: "\(a).log")
        await console.loadPreviousRun(sessionID: a)
        await console.loadPreviousRun(sessionID: a)
        #expect(console.store.entries(sessionID: a).map(\.text) == ["updated A", "A live"])
        #expect(console.store.entries(sessionID: a).map(\.fromPreviousRun) == [true, false])
        #expect(console.store.entries(sessionID: b).map(\.text) == ["old B"])
    }

    @Test("An in-flight read cannot restore a cleared console or affect the other chat")
    func clearInvalidatesPendingHistoryOnlyInThatChat() {
        let store = GenerationLogStore()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let a = "synthetic-a"
        let b = "synthetic-b"
        let aHistory = [GenerationLogEntry(date: date, text: "a older", fromPreviousRun: true)]
        let bHistory = [GenerationLogEntry(date: date, text: "b older", fromPreviousRun: true)]

        store.log(sessionID: a, "a visible before clear")
        #expect(store.beginHistoryLoad(sessionID: a))
        #expect(store.beginHistoryLoad(sessionID: b))
        #expect(!store.beginHistoryLoad(sessionID: a))
        store.clear(sessionID: a)
        #expect(store.entries(sessionID: a).isEmpty)
        store.log(sessionID: a, "a live after clear")
        store.log(sessionID: b, "b live")
        store.finishHistoryLoad(sessionID: a, aHistory)
        store.finishHistoryLoad(sessionID: b, bHistory)
        store.finishHistoryLoad(sessionID: b, bHistory)

        #expect(store.entries(sessionID: a).map(\.text) == ["a live after clear"])
        #expect(store.entries(sessionID: b).map(\.text) == ["b older", "b live"])
        #expect(!store.beginHistoryLoad(sessionID: a))
        #expect(!store.beginHistoryLoad(sessionID: b))
    }

    @Test("история встаёт перед живыми строками и вытесняется первой при переполнении")
    func insertHistoryRespectsCapacity() {
        let store = GenerationLogStore(capacity: 3)
        store.log(sessionID: "s", "live 1")
        store.log(sessionID: "s", "live 2")
        let history = ["h1", "h2", "h3"].map { GenerationLogEntry(date: Date(), text: $0, fromPreviousRun: true) }
        store.insertHistory(sessionID: "s", history)
        #expect(store.entries(sessionID: "s").map(\.text) == ["h3", "live 1", "live 2"])
    }

    @Test("штамп без года: год «сейчас», будущая дата — прошлый год; строка без штампа сохраняется")
    func stampParsing() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 10)))
        let entries = ChatConsoleHistory.entries(fromLines: [
            "31.12 23:59:58.250 ← reply",
            "",
            "строка без штампа",
            "01.01 00:00:01.000 → request"
        ], now: now, calendar: calendar)
        #expect(entries.map(\.text) == ["← reply", "строка без штампа", "→ request"])
        #expect(entries.allSatisfy { $0.fromPreviousRun })
        let first = calendar.dateComponents([.year, .month, .day, .second], from: entries[0].date)
        #expect(first.year == 2026 && first.month == 12 && first.day == 31 && first.second == 58)
        #expect(entries[1].date == entries[0].date, "строка без штампа берёт время соседней")
        #expect(calendar.component(.year, from: entries[2].date) == 2027)
    }
}
