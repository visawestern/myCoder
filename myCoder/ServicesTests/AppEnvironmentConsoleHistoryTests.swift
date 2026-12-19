import Foundation
import Testing
@testable import MyCoderServices
@testable import MyCoderServicesLogging

@MainActor
struct AppEnvironmentConsoleHistoryTests {
    @Test("Два окружения с одинаковым id загружают историю только своего sink")
    func sameSessionIDUsesSeparateFileHistory() async throws {
        let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let root = temporaryDirectory.appendingPathComponent("environment-console-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let homeA = root.appendingPathComponent("a", isDirectory: true)
        let homeB = root.appendingPathComponent("b", isDirectory: true)
        let session = "same-chat"

        let previousA = ChatConsoleFileSink.appLogs(homeDirectory: homeA)
        let previousB = ChatConsoleFileSink.appLogs(homeDirectory: homeB)
        await previousA.append(sessionID: session, line: "A previous", date: Date())
        await previousB.append(sessionID: session, line: "B previous", date: Date())

        let a = AppEnvironment(consoleFileSink: .appLogs(homeDirectory: homeA))
        let b = AppEnvironment(consoleFileSink: .appLogs(homeDirectory: homeB))
        let memoryOnly = AppEnvironment()
        await a.console.record(session, "A live")
        await b.console.record(session, "B live")
        await a.console.loadPreviousRun(sessionID: session)
        await b.console.loadPreviousRun(sessionID: session)
        await memoryOnly.console.loadPreviousRun(sessionID: session)

        #expect(a.console.store.entries(sessionID: session).map(\.text) == ["A previous", "A live"])
        #expect(b.console.store.entries(sessionID: session).map(\.text) == ["B previous", "B live"])
        #expect(a.console.logURL(sessionID: session) == previousA.logURL(sessionID: session))
        #expect(b.console.logURL(sessionID: session) == previousB.logURL(sessionID: session))
        #expect(a.console.logURL(sessionID: session) != b.console.logURL(sessionID: session))
        #expect(memoryOnly.console.store.entries(sessionID: session).isEmpty)
        #expect(memoryOnly.console.logURL(sessionID: session) == nil)
    }
}
