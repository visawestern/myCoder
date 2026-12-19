import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.2: ход веб-чата идёт через общий `TurnEngine`; движок и
/// водитель обмениваются запросами через почтовый ящик. Каждый запрос
/// получает ровно один ответ, закрытие ящика не подвешивает движок, а
/// вызовы из ответа страницы исполняются по одному разу.
@MainActor
@Suite("Ход веб-чата через движок (2.2)")
struct WebEngineMailboxTests {
    @Test("Закрытый ящик сразу отвечает отказом, ждущий запрос тоже получает отказ")
    func closeAbortsWaitingAndLaterRequests() async {
        let mailbox = WebEngineMailbox()
        let waiting = Task { await mailbox.ask { .step(id: $0, message: nil) } }
        // Дожидаемся, пока запрос дойдёт до очереди, и закрываем ящик.
        var iterator = mailbox.requests.makeAsyncIterator()
        guard case .step = await iterator.next() else {
            Issue.record("запрос шага не дошёл до водителя")
            return
        }
        mailbox.close()
        guard case .aborted = await waiting.value else {
            Issue.record("ждущий запрос не получил отказ")
            return
        }
        guard case .aborted = await mailbox.ask({ .step(id: $0, message: nil) }) else {
            Issue.record("запрос после закрытия не получил отказ")
            return
        }
    }

    @Test("Два вызова одного ответа: каждый исполнен один раз, результаты ушли одним сообщением")
    func twoCallsRunOnceAndResultsGoInOneMessage() async {
        let bridge = WebChatDriverTests.FakeBridge(responses: [
            "```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a.txt\"}}\n```\n"
                + "```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"b.txt\"}}\n```",
            "Both read. Done."
        ])
        let exec = WebChatDriverTests.RecordingExecutor { call in "content of \(call.arguments["path"] ?? "?")" }
        let driver = WebChatDriverTests().makeDriver(bridge: bridge, executor: exec)

        var events: [WebChatEvent] = []
        await driver.runTurn(userMessage: "read both", isFirstMessage: false) { events.append($0) }

        #expect(exec.executed.map { $0.arguments["path"] } == ["a.txt", "b.txt"])
        #expect(bridge.logicalTyped.count == 2)
        let results = bridge.logicalTyped.last ?? ""
        #expect(results.contains("content of a.txt") && results.contains("content of b.txt"))
        #expect(events.contains(.final("Both read. Done.")))
        #expect(events.filter { if case .toolCall = $0 { return true }; return false }.count == 2)
    }

    @Test("Предел шагов движка: вызовы последнего шага не исполняются")
    func iterationLimitDoesNotRunLastStepCalls() async {
        let bridge = WebChatDriverTests.FakeBridge(responses: [
            "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \"a\"}}\n```",
            "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \"b\"}}\n```",
        ])
        let exec = WebChatDriverTests.RecordingExecutor { _ in "[]" }
        var driver = WebChatDriver(
            bridge: bridge, executor: exec, selectors: WebChatDriverTests().selectors,
            config: WebProviderConfig(vendor: .kimi, toolCallDelayMs: 0, maxToolIterations: 2, acknowledgedToS: true),
            projectRoot: "/proj", accessLevel: .askBeforeChanges,
            randomUnit: { 0.5 }, pollIntervalMs: 0, stabilityChecks: 1)
        driver.injectModelAndEffortEnabled = false

        var events: [WebChatEvent] = []
        await driver.runTurn(userMessage: "loop", isFirstMessage: false) { events.append($0) }

        #expect(exec.executed.map { $0.arguments["path"] } == ["a"])
        #expect(events.contains(.iterationLimitReached))
        #expect(!events.contains { if case .final = $0 { return true }; return false })
    }
}
