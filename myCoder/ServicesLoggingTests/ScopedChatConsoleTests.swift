import Foundation
import Testing

@testable import MyCoderServicesLogging

@MainActor
struct ScopedChatConsoleTests {
    @Test("Журнал без файла не делит строки и статус одноимённых сессий")
    func memoryIsolation() async {
        let a = ChatConsole(store: GenerationLogStore())
        let b = ChatConsole(store: GenerationLogStore())
        let session = "same-chat"

        await a.record(session, "A first\nline")
        a.store.setStatus(sessionID: session, "A retry")
        #expect(a.store.entries(sessionID: session).map(\.text) == ["A first ⏎ line"])
        #expect(a.store.status(sessionID: session) == "A retry")
        #expect(b.store.entries(sessionID: session).isEmpty)
        #expect(b.store.status(sessionID: session) == nil)

        await b.record(session, "B first")
        b.store.setStatus(sessionID: session, "B retry")
        a.store.setStatus(sessionID: session, nil)
        a.store.clear(sessionID: session)
        await a.loadPreviousRun(sessionID: session)
        #expect(a.store.entries(sessionID: session).isEmpty)
        #expect(a.store.status(sessionID: session) == nil)
        #expect(b.store.entries(sessionID: session).map(\.text) == ["B first"])
        #expect(b.store.status(sessionID: session) == "B retry")
        #expect(a.logURL(sessionID: session) == nil)
        #expect(b.logURL(sessionID: session) == nil)
    }

    @Test("Журнал открывает свой файл, отделяет прошлый запуск и не читает соседа")
    func independentHistoryAndRevealURL() async throws {
        let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let root = temporaryDirectory.appendingPathComponent("mycoder-console-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let aDir = root.appendingPathComponent("a", isDirectory: true)
        let bDir = root.appendingPathComponent("b", isDirectory: true)
        let session = "same-chat"
        let date = Date().addingTimeInterval(-60)
        await ChatConsoleFileSink(directory: aDir).append(sessionID: session, line: "A history", date: date)
        await ChatConsoleFileSink(directory: bDir).append(sessionID: session, line: "B history", date: date)

        let a = ChatConsole(store: GenerationLogStore(), fileSink: ChatConsoleFileSink(directory: aDir))
        let b = ChatConsole(store: GenerationLogStore(), fileSink: ChatConsoleFileSink(directory: bDir))
        await a.record(session, "A live")
        await b.record(session, "B live")
        await a.loadPreviousRun(sessionID: session)
        await b.loadPreviousRun(sessionID: session)
        await a.loadPreviousRun(sessionID: session)

        let aEntries = a.store.entries(sessionID: session)
        let bEntries = b.store.entries(sessionID: session)
        #expect(aEntries.map(\.text) == ["A history", "A live"])
        #expect(bEntries.map(\.text) == ["B history", "B live"])
        #expect(aEntries.map(\.fromPreviousRun) == [true, false])
        #expect(bEntries.map(\.fromPreviousRun) == [true, false])
        let aURL = try #require(a.logURL(sessionID: session))
        let bURL = try #require(b.logURL(sessionID: session))
        #expect(aURL == aDir.appendingPathComponent("same-chat.log"))
        #expect(bURL == bDir.appendingPathComponent("same-chat.log"))
        #expect(try String(contentsOf: aURL, encoding: .utf8).contains("A live"))
        #expect(try String(contentsOf: bURL, encoding: .utf8).contains("B live"))

        a.store.clear(sessionID: session)
        await a.loadPreviousRun(sessionID: session)
        #expect(a.store.entries(sessionID: session).isEmpty)
        #expect(b.store.entries(sessionID: session) == bEntries)
    }
}
