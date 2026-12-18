import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.8: переезд хода на новую сессию веб-чата не
/// повторяет уже исполненные действия — затравка перечисляет их.
@MainActor
@Suite("WebTurnActionLog — сделанное за ход переносится в новую сессию")
struct WebTurnActionLogTests {

    @Test("Пустой журнал не добавляет блок в затравку")
    func emptyLogHasNoCarryOver() {
        #expect(WebTurnActionLog().carryOver() == nil)
    }

    @Test("Запись кратка: аргументы по имени, служебные скрыты, длинное обрезано в одну строку")
    func entryIsCompact() throws {
        var log = WebTurnActionLog()
        log.record(WebToolCall(name: "run_command", arguments: [
            "command": "swift test\n--filter Rotation",
            "cwd": "/proj",
            "__mycoder_truncated": "0",
        ]), result: "line one\nline two")
        log.record(WebToolCall(name: "write_file", arguments: ["path": "a.swift",
                                                                 "content": String(repeating: "x", count: 500)]),
                   result: String(repeating: "y", count: 500))
        let text = try #require(log.carryOver())
        #expect(text.contains("do NOT repeat"))
        #expect(text.contains("1. run_command(command: swift test --filter Rotation, cwd: /proj) → line one line two"))
        #expect(!text.contains("__mycoder"))
        let second = try #require(text.split(separator: "\n").last)
        #expect(second.hasPrefix("2. write_file(content: "))
        #expect(second.contains("path: a.swift"))
        #expect(second.count < 260, "длинные аргументы и результат обрезаны: \(second.count)")
    }

    @Test("Сверх предела остаются последние действия, ранние только посчитаны")
    func keepsLatestEntries() throws {
        var log = WebTurnActionLog()
        for index in 0..<(WebTurnActionLog.maxEntries + 5) {
            log.record(WebToolCall(name: "read_file", arguments: ["path": "f\(index)"]), result: "ok")
        }
        #expect(log.entries.count == WebTurnActionLog.maxEntries)
        #expect(log.dropped == 5)
        let text = try #require(log.carryOver())
        #expect(text.contains("(5 earlier actions are not listed.)"))
        #expect(!text.contains("path: f4)"))
        #expect(text.contains("path: f5)"))
    }

    @Test("Предел длины сессии после вызова: новая сессия получает сделанное и не исполняет его снова")
    func sessionRestartCarriesExecutedActions() async throws {
        let bridge = WebChatDriverTests.FakeBridge(responses: [
            "```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a.js\"}}\n```",
            "Your conversation with Kimi is getting too long. Try starting a new session.",
            "Continuing. Done.",
        ])
        let exec = WebChatDriverTests.RecordingExecutor { _ in "const a = 1" }
        var driver = WebChatDriver(
            bridge: bridge, executor: exec,
            selectors: WebVendorSelectors(input: "textarea", sendButton: "button.send",
                                          responseContainer: "div.response", stopButton: "button.stop"),
            config: WebProviderConfig(vendor: .kimi, toolCallDelayMs: 0, acknowledgedToS: true),
            projectRoot: "/proj",
            accessLevel: .askBeforeChanges)
        driver.injectModelAndEffortEnabled = false
        driver.randomUnit = { 0.5 }
        driver.pollIntervalMs = 0
        driver.stabilityChecks = 1

        var events: [WebChatEvent] = []
        await driver.runTurn(userMessage: "проверь a.js", isFirstMessage: false) { events.append($0) }

        #expect(events.contains(.sessionRestarted))
        #expect(events.contains(.final("Continuing. Done.")))
        #expect(exec.executed.map(\.name) == ["read_file"], "после перезапуска вызов не повторён")
        let seed = try #require(bridge.logicalTyped.last { $0.contains("ALREADY EXECUTED") },
                                "затравка новой сессии перечисляет сделанное")
        #expect(seed.contains("read_file(path: a.js) → const a = 1"))
    }
}
